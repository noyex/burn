import {
  LayoutError,
  encodeLayoutDocument,
  type LayoutDocument,
  type LayoutScreen,
} from "./document";
import { normalizeLayoutDocument, packScreen } from "./engine";

export interface LayoutHistoryState {
  readonly current: LayoutDocument;
  readonly baseline: LayoutDocument;
  readonly undoStack: readonly LayoutDocument[];
  readonly redoStack: readonly LayoutDocument[];
  readonly maxDepth: number;
}

function documentsEqual(a: LayoutDocument, b: LayoutDocument): boolean {
  return encodeLayoutDocument(a, false) === encodeLayoutDocument(b, false);
}

function pushUndo(
  stack: readonly LayoutDocument[],
  snapshot: LayoutDocument,
  maxDepth: number,
): LayoutDocument[] {
  const next = [...stack, snapshot];
  if (next.length > maxDepth) {
    return next.slice(next.length - maxDepth);
  }
  return next;
}

export function createLayoutHistory(
  document: LayoutDocument,
  options?: { baseline?: LayoutDocument; maxDepth?: number },
): LayoutHistoryState {
  const current = normalizeLayoutDocument(document);
  const baseline = options?.baseline ? normalizeLayoutDocument(options.baseline) : structuredClone(current);
  const maxDepth = Math.max(1, options?.maxDepth ?? 100);
  return {
    current,
    baseline,
    undoStack: [],
    redoStack: [],
    maxDepth,
  };
}

export function canUndoLayout(history: LayoutHistoryState): boolean {
  return history.undoStack.length > 0;
}

export function canRedoLayout(history: LayoutHistoryState): boolean {
  return history.redoStack.length > 0;
}

/** Applies a pure document mutation; no-op edits leave the undo stack untouched. */
export function applyLayoutChange(
  history: LayoutHistoryState,
  transform: (doc: LayoutDocument) => LayoutDocument,
): LayoutHistoryState {
  const nextDoc = transform(history.current);
  if (documentsEqual(nextDoc, history.current)) {
    return history;
  }
  return {
    ...history,
    current: nextDoc,
    undoStack: pushUndo(history.undoStack, history.current, history.maxDepth),
    redoStack: [],
  };
}

export function undoLayout(history: LayoutHistoryState): LayoutHistoryState {
  if (history.undoStack.length === 0) return history;
  const previous = history.undoStack[history.undoStack.length - 1];
  return {
    ...history,
    current: previous,
    undoStack: history.undoStack.slice(0, -1),
    redoStack: [...history.redoStack, history.current],
  };
}

export function redoLayout(history: LayoutHistoryState): LayoutHistoryState {
  if (history.redoStack.length === 0) return history;
  const restored = history.redoStack[history.redoStack.length - 1];
  return {
    ...history,
    current: restored,
    undoStack: pushUndo(history.undoStack, history.current, history.maxDepth),
    redoStack: history.redoStack.slice(0, -1),
  };
}

/** Resets to an explicit target layout while keeping the reset undoable. */
export function resetLayout(history: LayoutHistoryState, target: LayoutDocument): LayoutHistoryState {
  const normalized = normalizeLayoutDocument(target);
  if (documentsEqual(normalized, history.current)) return history;
  return {
    ...history,
    current: normalized,
    undoStack: pushUndo(history.undoStack, history.current, history.maxDepth),
    redoStack: [],
  };
}

export function resetLayoutToBaseline(history: LayoutHistoryState): LayoutHistoryState {
  return resetLayout(history, history.baseline);
}

/** Resets a single screen to `replacement` or its baseline counterpart, preserving undo. */
export function resetLayoutScreen(
  history: LayoutHistoryState,
  profileId: string,
  screenId: string,
  replacement?: LayoutScreen,
): LayoutHistoryState {
  let targetScreen: LayoutScreen;
  if (replacement) {
    targetScreen = packScreen(replacement);
  } else {
    const baseProfile = history.baseline.profiles.find((p) => p.id === profileId);
    const baseScreen = baseProfile?.screens.find((s) => s.id === screenId);
    if (!baseScreen) {
      throw new LayoutError("screenNotFound", `Layout screen not found: ${screenId}.`);
    }
    targetScreen = structuredClone(baseScreen);
  }

  return applyLayoutChange(history, (doc) => {
    const next = structuredClone(doc);
    const profile = next.profiles.find((p) => p.id === profileId);
    if (!profile) throw new LayoutError("profileNotFound", `Layout profile not found: ${profileId}.`);
    const sIdx = profile.screens.findIndex((s) => s.id === screenId);
    if (sIdx < 0) throw new LayoutError("screenNotFound", `Layout screen not found: ${screenId}.`);
    profile.screens[sIdx] = packScreen({ ...targetScreen, id: screenId });
    return normalizeLayoutDocument(next);
  });
}
