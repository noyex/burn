/**
 * Host integration logic for portable `.burn` files in Windows Burn UI.
 * Pure, framework-agnostic state helpers + explicit two-phase import/export orchestration
 * that never auto-binds accounts, never overwrites user/built-in themes, and prevents
 * stale autosave races.
 */

import {
  BUILT_IN_THEME_NAMES,
  BURN_FILE_FORMAT,
  BurnFileError,
  exportLayoutBurnFile,
  exportProfileBurnFile,
  exportThemeBurnFile,
  exportTileStyleBurnFile,
  inspectBurnFile,
  materializeLayoutImport,
  materializeProfileImport,
  materializeThemeImport,
  materializeTileStyleImport,
  slugifyThemeId,
  type BurnAccountDescriptor,
  type BurnAccountMapping,
  type BurnDecodedImport,
  type BurnExportResult,
  type BurnFileIssue,
  type BurnFileIssueCode,
  type BurnJsonObject,
  type BurnLocalAccount,
} from "../burnFile";
import type { LayoutDocument, LayoutProfile, LayoutWidget } from "../layoutEngine";
import type { LayoutEditorController } from "../layoutEditor";
import { PROVIDER_NAME, type SavedTheme, type Snapshot } from "../types";
import type { ThemeDocument } from "../themeStudio";

export interface BurnLocalAccountChoice {
  id: string;
  kind: "account" | "accountGroup";
  provider?: string;
  title: string;
  subtitle?: string;
}

export interface BurnTileTarget {
  profileId: string;
  screenId: string;
  widgetId: string;
}

export interface PendingBurnImport {
  sourceFileName: string;
  decoded: BurnDecodedImport;
  accountMapping: BurnAccountMapping;
  activateImported: boolean;
  targetTile: BurnTileTarget | null;
  applyError: string | null;
}

export interface BurnImportFailure {
  sourceFileName: string;
  message: string;
}

export interface BurnOutcomeNotice {
  title: string;
  omissions: string[];
}

export interface BurnWorkspaceActions {
  exportLayout: () => void;
  exportProfile: (profile: LayoutProfile, includeTheme: boolean) => void;
  exportTileStyle: (widget: LayoutWidget) => void;
  importBurnFile: (targetTile?: BurnTileTarget | null) => void;
}

export interface BurnOsFilePayload {
  fileName: string;
  content: string | null;
  error: string | null;
}

export interface BurnImportQueueSnapshot {
  pending: PendingBurnImport | null;
  failure: BurnImportFailure | null;
  bufferedCount: number;
}

export interface BurnImportQueue {
  readonly pending: PendingBurnImport | null;
  readonly failure: BurnImportFailure | null;
  readonly bufferedCount: number;
  openContent: (content: string, fileName: string, targetTile?: BurnTileTarget | null) => void;
  openPayload: (payload: BurnOsFilePayload, targetTile?: BurnTileTarget | null) => void;
  openFailure: (sourceFileName: string, message: string) => void;
  updatePending: (next: PendingBurnImport | null) => void;
  cancel: () => Promise<void>;
  completeCurrent: () => Promise<void>;
  drain: () => Promise<void>;
}

/**
 * Serializes OS `.burn` file queue draining on Windows so concurrent startup/event triggers
 * never issue overlapping `takePending` calls or overwrite an active preview and its mappings.
 */
export function createBurnImportQueue(options: {
  takePending: () => Promise<BurnOsFilePayload | null>;
  isBusy?: () => boolean;
  onChange?: (state: BurnImportQueueSnapshot) => void;
}): BurnImportQueue {
  let pending: PendingBurnImport | null = null;
  let failure: BurnImportFailure | null = null;
  const buffered: BurnOsFilePayload[] = [];
  let inFlightDrain: Promise<void> | null = null;
  let drainRequested = false;

  const isActive = () => pending !== null || failure !== null;
  const isBusy = () => Boolean(options.isBusy?.());
  const notify = () => {
    options.onChange?.({ pending, failure, bufferedCount: buffered.length });
  };

  const openContent = (
    content: string,
    fileName: string,
    targetTile: BurnTileTarget | null = null,
  ) => {
    const result = createPendingBurnImport(content, fileName, targetTile);
    if (result.pending) {
      pending = result.pending;
      failure = null;
    } else if (result.failure) {
      pending = null;
      failure = result.failure;
    }
    notify();
  };

  const openFailure = (sourceFileName: string, message: string) => {
    pending = null;
    failure = { sourceFileName, message };
    notify();
  };

  const openPayload = (
    payload: BurnOsFilePayload,
    targetTile: BurnTileTarget | null = null,
  ) => {
    if (payload.error || payload.content === null) {
      openFailure(payload.fileName, payload.error ?? "Could not read .burn file.");
      return;
    }
    openContent(payload.content, payload.fileName, targetTile);
  };

  const updatePending = (next: PendingBurnImport | null) => {
    pending = next;
    notify();
  };

  const drain = (): Promise<void> => {
    if (isActive() || isBusy()) return Promise.resolve();
    if (buffered.length > 0) {
      const next = buffered.shift()!;
      openPayload(next);
      return Promise.resolve();
    }
    if (inFlightDrain) {
      drainRequested = true;
      return inFlightDrain;
    }

    const run = (async () => {
      try {
        const payload = await options.takePending();
        if (!payload) return;
        // Re-check after await so a picker preview or busy apply is never clobbered.
        if (isActive() || isBusy()) {
          buffered.push(payload);
          notify();
          return;
        }
        openPayload(payload);
      } catch {
        // Ignore IPC errors outside Tauri.
      } finally {
        inFlightDrain = null;
        if (drainRequested) {
          drainRequested = false;
          if (!isActive() && !isBusy()) {
            void drain();
          }
        }
      }
    })();

    inFlightDrain = run;
    return run;
  };

  const cancel = async (): Promise<void> => {
    if (isBusy()) return;
    pending = null;
    failure = null;
    notify();
    await drain();
  };

  const completeCurrent = async (): Promise<void> => {
    pending = null;
    failure = null;
    notify();
    await drain();
  };

  return {
    get pending() {
      return pending;
    },
    get failure() {
      return failure;
    },
    get bufferedCount() {
      return buffered.length;
    },
    openContent,
    openPayload,
    openFailure,
    updatePending,
    cancel,
    completeCurrent,
    drain,
  };
}

/**
 * Formats sanitizer diagnostics into plain, human-readable omission lines for export and import UIs.
 */
export function summarizeBurnIssues(
  issues: readonly BurnFileIssue[],
  context: "export" | "import",
): string[] {
  if (issues.length === 0) return [];
  const counts = new Map<BurnFileIssueCode, number>();
  for (const issue of issues) {
    counts.set(issue.code, (counts.get(issue.code) ?? 0) + 1);
  }

  const lines: string[] = [];
  const images = counts.get("droppedImage") ?? 0;
  if (images > 0) {
    const noun = images === 1 ? "Local background image was" : `${images} local background images were`;
    lines.push(`${noun} omitted (.burn files do not bundle image files).`);
  }
  const options = counts.get("droppedOption") ?? 0;
  if (options > 0) {
    const noun = options === 1
      ? "An external link or unsupported widget option was"
      : `${options} external links or unsupported widget options were`;
    lines.push(`${noun} omitted for safety and portability.`);
  }
  const anonymized = counts.get("anonymizedAccount") ?? 0;
  if (anonymized > 0) {
    const noun = anonymized === 1 ? "1 account or group reference was" : `${anonymized} account or group references were`;
    lines.push(`${noun} replaced with anonymous placeholders.`);
  }
  const titles = counts.get("droppedTitle") ?? 0;
  if (titles > 0) {
    const noun = titles === 1 ? "1 personal account title was" : `${titles} personal account titles were`;
    lines.push(`${noun} stripped.`);
  }
  if ((counts.get("deviceSettings") ?? 0) > 0) {
    lines.push(
      context === "export"
        ? "Device Shelf settings (capture and retention) were omitted."
        : "Your local Shelf capture and retention settings will be kept.",
    );
  }
  const keys = counts.get("droppedKey") ?? 0;
  if (keys > 0) {
    const noun = keys === 1 ? "1 unrecognized or personal key was" : `${keys} unrecognized or personal keys were`;
    lines.push(`${noun} skipped.`);
  }
  const adjusted =
    (counts.get("invalidValue") ?? 0) +
    (counts.get("clamped") ?? 0) +
    (counts.get("replacedName") ?? 0) +
    (counts.get("renamedId") ?? 0) +
    (counts.get("unusedAccount") ?? 0);
  if (adjusted > 0) {
    const noun = adjusted === 1 ? "1 value was" : `${adjusted} values were`;
    lines.push(`${noun} sanitized to fit portable limits.`);
  }
  return lines;
}

export function suggestedBurnFileName(name: string, fallback: string): string {
  const slug = name
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "")
    .slice(0, 48);
  return `${slug || fallback}.${BURN_FILE_FORMAT.fileExtension}`;
}

export function buildLocalAccountProviders(snap: Snapshot): Record<string, string> {
  const providers: Record<string, string> = {};
  for (const [id, entry] of Object.entries(snap.accounts)) {
    if (entry) providers[id] = entry.account.provider;
  }
  const known = new Set(["claude", "codex", "cursor", "antigravity"]);
  for (const id of Object.keys(snap.settings.accountSettings.preferences)) {
    if (!providers[id]) {
      const prefix = id.split("/")[0];
      if (prefix && known.has(prefix)) providers[id] = prefix;
    }
  }
  for (const group of snap.settings.accountSettings.groups) {
    for (const id of group.accountIDs) {
      if (!providers[id]) {
        const prefix = id.split("/")[0];
        if (prefix && known.has(prefix)) providers[id] = prefix;
      }
    }
  }
  return providers;
}

export function buildLocalAccountChoices(snap: Snapshot): BurnLocalAccountChoice[] {
  const choices: BurnLocalAccountChoice[] = [];
  const prefs = snap.settings.accountSettings.preferences;
  const seen = new Set<string>();

  const accountEntries = Object.values(snap.accounts)
    .filter((entry): entry is NonNullable<typeof entry> => Boolean(entry))
    .sort((a, b) => {
      if (a.account.provider !== b.account.provider) {
        return a.account.provider.localeCompare(b.account.provider);
      }
      return a.account.id.localeCompare(b.account.id);
    });

  for (const entry of accountEntries) {
    const id = entry.account.id;
    seen.add(id);
    const customLabel = prefs[id]?.label?.trim();
    const title = customLabel || entry.account.label?.trim() || PROVIDER_NAME[entry.account.provider];
    choices.push({
      id,
      kind: "account",
      provider: entry.account.provider,
      title,
      subtitle: PROVIDER_NAME[entry.account.provider],
    });
  }

  const remembered = new Set<string>([
    ...Object.keys(prefs),
    ...snap.settings.accountSettings.groups.flatMap((g) => g.accountIDs),
  ]);
  const known = new Set(["claude", "codex", "cursor", "antigravity"]);
  for (const id of Array.from(remembered).sort()) {
    if (seen.has(id)) continue;
    const prefix = id.split("/")[0];
    const provider = prefix && known.has(prefix) ? prefix : undefined;
    const customLabel = prefs[id]?.label?.trim();
    const subtitle = provider ? PROVIDER_NAME[provider as keyof typeof PROVIDER_NAME] : undefined;
    choices.push({
      id,
      kind: "account",
      provider,
      title: customLabel || subtitle || id,
      subtitle,
    });
  }

  for (const group of snap.settings.accountSettings.groups) {
    const count = group.accountIDs.length;
    choices.push({
      id: group.id,
      kind: "accountGroup",
      title: group.name,
      subtitle: `${count} ${count === 1 ? "account" : "accounts"}`,
    });
  }
  return choices;
}

export function matchingLocalChoices(
  descriptor: BurnAccountDescriptor,
  choices: readonly BurnLocalAccountChoice[],
): BurnLocalAccountChoice[] {
  const sameKind = choices.filter((c) => c.kind === descriptor.kind);
  if (!descriptor.provider) return sameKind;
  const exact = sameKind.filter((c) => c.provider === descriptor.provider);
  const rest = sameKind.filter((c) => c.provider !== descriptor.provider);
  return [...exact, ...rest];
}

export function hasExportableThemeContent(themeDoc: ThemeDocument | null | undefined): boolean {
  if (!themeDoc || typeof themeDoc !== "object" || Array.isArray(themeDoc)) return false;
  return Object.keys(themeDoc).some((key) => key !== "name");
}

export function extractWidgetInstanceLayer(
  themeDoc: ThemeDocument | null | undefined,
  widgetId: string,
): BurnJsonObject | undefined {
  const instances = themeDoc?.overrides?.["widget-instances"];
  if (!instances || typeof instances !== "object") return undefined;
  const layer = instances[widgetId];
  if (!layer || typeof layer !== "object" || Array.isArray(layer)) return undefined;
  if (Object.keys(layer).length === 0) return undefined;
  return layer as unknown as BurnJsonObject;
}

export function buildMergedTileStyleThemeDocument(
  baseThemeDoc: ThemeDocument | null | undefined,
  baseTitle: string,
  widgetId: string,
  layer: BurnJsonObject,
  existingThemeIds: ReadonlySet<string>,
): { desiredId: string; document: ThemeDocument } {
  const cloned: ThemeDocument = baseThemeDoc
    ? (JSON.parse(JSON.stringify(baseThemeDoc)) as ThemeDocument)
    : {};
  const cleanBase = baseTitle.trim();
  const nextTitle = !cleanBase || cleanBase === "Default" ? "Tile Style Theme" : `${cleanBase} Styled`;
  cloned.name = nextTitle;
  cloned.overrides = {
    ...(cloned.overrides ?? {}),
    "widget-instances": {
      ...(cloned.overrides?.["widget-instances"] ?? {}),
      [widgetId]: JSON.parse(JSON.stringify(layer)),
    },
  };
  const desiredId = slugifyThemeId(nextTitle, existingThemeIds);
  return { desiredId, document: cloned };
}

// MARK: - Export Preparation (Pure)

export function prepareThemeBurnExport(themeDoc: ThemeDocument, name?: string): BurnExportResult {
  if (!hasExportableThemeContent(themeDoc)) {
    throw new BurnFileError(
      "emptyPayload",
      "theme",
      "The built-in Default look has no overrides to export. Pick or customize a theme first.",
    );
  }
  return exportThemeBurnFile(themeDoc as unknown as BurnJsonObject, { name });
}

export function prepareLayoutBurnExport(
  document: LayoutDocument,
  snap: Snapshot,
  name = "Burn Layout",
): BurnExportResult {
  return exportLayoutBurnFile(document, {
    name,
    localAccountProviders: buildLocalAccountProviders(snap),
  });
}

export function prepareProfileBurnExport(
  profile: LayoutProfile,
  themeDoc: ThemeDocument | null | undefined,
  snap: Snapshot,
  name?: string,
): BurnExportResult {
  const embedTheme = hasExportableThemeContent(themeDoc)
    ? (themeDoc as unknown as BurnJsonObject)
    : undefined;
  return exportProfileBurnFile(profile, {
    name: name ?? profile.name,
    theme: embedTheme,
    localAccountProviders: buildLocalAccountProviders(snap),
  });
}

export function prepareTileStyleBurnExport(
  widget: LayoutWidget,
  activeThemeDoc: ThemeDocument | null | undefined,
  fallbackSurfaceToken: string,
): BurnExportResult {
  const layer = extractWidgetInstanceLayer(activeThemeDoc, widget.id);
  const surfaceToken = widget.themeRef?.surfaceToken ?? fallbackSurfaceToken;
  const appearance = widget.themeRef?.appearance;
  return exportTileStyleBurnFile({
    surfaceToken,
    appearance,
    layer,
    name: widget.source.domain === "account" || widget.source.domain === "accountGroup"
      ? "Tile Style" : widget.title ?? "Tile Style",
  });
}

// MARK: - Pure Inspection & Validation

export function createPendingBurnImport(
  content: string,
  sourceFileName: string,
  targetTile: BurnTileTarget | null = null,
): { pending?: PendingBurnImport; failure?: BurnImportFailure } {
  try {
    const decoded = inspectBurnFile(content);
    return {
      pending: {
        sourceFileName,
        decoded,
        accountMapping: { accounts: {}, accountGroups: {} },
        activateImported: true,
        targetTile,
        applyError: null,
      },
    };
  } catch (err) {
    return {
      failure: {
        sourceFileName,
        message: err instanceof Error ? err.message : "Could not read .burn file.",
      },
    };
  }
}

export function canApplyBurnImport(
  pending: PendingBurnImport,
  document: LayoutDocument,
  snap: Snapshot,
): boolean {
  const choices = buildLocalAccountChoices(snap);
  const availableKeys = new Set(choices.map((c) => `${c.kind}:${c.id}`));
  for (const descriptor of pending.decoded.preview.requiredAccountMappings) {
    const mapped =
      descriptor.kind === "account"
        ? pending.accountMapping.accounts[descriptor.id]
        : pending.accountMapping.accountGroups[descriptor.id];
    if (!mapped || !availableKeys.has(`${descriptor.kind}:${mapped}`)) {
      return false;
    }
  }
  if (pending.decoded.document.kind === "tileStyle") {
    const target = pending.targetTile;
    if (!target) return false;
    const profile = document.profiles.find((p) => p.id === target.profileId);
    const screen = profile?.screens.find((s) => s.id === target.screenId);
    return Boolean(screen?.widgets.some((w) => w.id === target.widgetId));
  }
  return true;
}

// MARK: - Explicit Confirmation Materialize & Apply

export interface BurnImportApplyContext {
  controller: LayoutEditorController;
  snap: Snapshot;
  getSnap?: () => Snapshot;
  selectedThemeId: string | null;
  readThemeJson: (id: string | null) => Promise<ThemeDocument>;
  saveThemeNew: (desiredId: string, document: ThemeDocument, select: boolean) => Promise<SavedTheme>;
  deleteTheme?: (id: string) => Promise<void>;
  onThemeSaved: (id: string) => void;
}

function resolveCurrentApplyState(ctx: BurnImportApplyContext) {
  const snap = ctx.getSnap ? ctx.getSnap() : ctx.snap;
  const existingThemeIds = new Set<string>([
    ...BUILT_IN_THEME_NAMES,
    ...snap.theme.available.map((t) => t.id.toLowerCase()),
  ]);
  const localChoices = buildLocalAccountChoices(snap);
  const availableLocalAccounts: BurnLocalAccount[] = localChoices.map((c) => ({
    id: c.id,
    kind: c.kind,
    provider: c.provider,
  }));
  const activeShelf = ctx.controller.activeProfile.screens.find((screen) => screen.kind === "shelf")?.shelf;
  const localShelfPolicy = {
    retentionDays: snap.settings.shelfRetentionDays,
    captureEnabled: activeShelf?.captureEnabled ?? true,
  };
  return { snap, existingThemeIds, availableLocalAccounts, localShelfPolicy };
}

async function cleanupOwnedTheme(
  createdThemeId: string | null,
  deleteTheme: BurnImportApplyContext["deleteTheme"],
): Promise<void> {
  if (!createdThemeId || !deleteTheme) return;
  try {
    await deleteTheme(createdThemeId);
  } catch {
    // Best-effort cleanup of import-owned theme; never mask the original apply error.
  }
}

function relinkProfileThemeId(
  document: LayoutDocument,
  profileId: string,
  fromThemeId: string,
  toThemeId: string,
): LayoutDocument {
  if (fromThemeId === toThemeId) return document;
  return {
    ...document,
    profiles: document.profiles.map((profile) => {
      if (profile.id !== profileId) return profile;
      return {
        ...profile,
        themeRef:
          profile.themeRef?.themeId === fromThemeId
            ? { ...profile.themeRef, themeId: toThemeId }
            : profile.themeRef,
        screens: profile.screens.map((screen) => ({
          ...screen,
          themeRef:
            screen.themeRef?.themeId === fromThemeId
              ? { ...screen.themeRef, themeId: toThemeId }
              : screen.themeRef,
          groups: screen.groups.map((group) => ({
            ...group,
            themeRef:
              group.themeRef?.themeId === fromThemeId
                ? { ...group.themeRef, themeId: toThemeId }
                : group.themeRef,
          })),
          widgets: screen.widgets.map((widget) => ({
            ...widget,
            themeRef:
              widget.themeRef?.themeId === fromThemeId
                ? { ...widget.themeRef, themeId: toThemeId }
                : widget.themeRef,
          })),
        })),
      };
    }),
  };
}

export async function applyPendingBurnImport(
  pending: PendingBurnImport,
  ctx: BurnImportApplyContext,
): Promise<BurnOutcomeNotice> {
  const initialState = resolveCurrentApplyState(ctx);
  const omissions = summarizeBurnIssues(pending.decoded.preview.issues, "import");

  switch (pending.decoded.document.kind) {
    case "theme": {
      const plan = materializeThemeImport(pending.decoded, {
        existingThemeIds: initialState.existingThemeIds,
      });
      const saved = await ctx.saveThemeNew(
        plan.suggestedThemeId,
        plan.themeJSON as unknown as ThemeDocument,
        pending.activateImported,
      );
      if (pending.activateImported) {
        ctx.onThemeSaved(saved.id);
      }
      return {
        title: `Imported theme "${pending.decoded.document.name}" as ${saved.id}.json`,
        omissions,
      };
    }

    case "layout": {
      const plan = materializeLayoutImport(pending.decoded, {
        existingDocument: ctx.controller.document,
        strategy: "appendProfiles",
        accountMapping: pending.accountMapping,
        availableLocalAccounts: initialState.availableLocalAccounts,
        localShelfPolicy: initialState.localShelfPolicy,
      });
      ctx.controller.applyImportedDocument(plan.document, {
        activateProfileId: pending.activateImported ? plan.importedProfileIds[0] : undefined,
        announcement: `Imported layout "${pending.decoded.document.name}"`,
      });
      const count = plan.importedProfileIds.length;
      return {
        title: `Added ${count} ${count === 1 ? "profile" : "profiles"} from "${pending.decoded.document.name}"`,
        omissions,
      };
    }

    case "profile": {
      const initialPlan = materializeProfileImport(pending.decoded, ctx.controller.document, {
        existingThemeIds: initialState.existingThemeIds,
        accountMapping: pending.accountMapping,
        availableLocalAccounts: initialState.availableLocalAccounts,
        localShelfPolicy: initialState.localShelfPolicy,
        activate: pending.activateImported,
      });
      if (!initialPlan.embeddedTheme) {
        ctx.controller.applyImportedDocument(initialPlan.document, {
          activateProfileId: pending.activateImported ? initialPlan.importedProfileId : undefined,
          announcement: `Imported profile "${pending.decoded.document.name}"`,
        });
        return {
          title: `Imported profile "${pending.decoded.document.name}"`,
          omissions,
        };
      }

      let createdThemeId: string | null = null;
      let createdThemeText = initialPlan.embeddedTheme.themeText;
      const saved = await ctx.saveThemeNew(
        initialPlan.embeddedTheme.suggestedThemeId,
        initialPlan.embeddedTheme.themeJSON as unknown as ThemeDocument,
        false,
      );
      createdThemeId = saved.id;

      try {
        // Re-read current document and snapshot after await so concurrent edits/account updates survive.
        let freshState = resolveCurrentApplyState(ctx);
        let freshThemeIds = new Set(freshState.existingThemeIds);
        freshThemeIds.add(createdThemeId.toLowerCase());
        let freshPlan = materializeProfileImport(pending.decoded, ctx.controller.document, {
          existingThemeIds: freshThemeIds,
          accountMapping: pending.accountMapping,
          availableLocalAccounts: freshState.availableLocalAccounts,
          localShelfPolicy: freshState.localShelfPolicy,
          activate: pending.activateImported,
        });

        if (freshPlan.embeddedTheme && freshPlan.embeddedTheme.themeText !== createdThemeText) {
          // Concurrent layout changes altered colliding widget/screen IDs across await:
          // clean up the newly created theme and re-save with the final remapped scopes.
          const staleId = createdThemeId;
          createdThemeId = null;
          await cleanupOwnedTheme(staleId, ctx.deleteTheme);
          const resaved = await ctx.saveThemeNew(
            freshPlan.embeddedTheme.suggestedThemeId,
            freshPlan.embeddedTheme.themeJSON as unknown as ThemeDocument,
            false,
          );
          createdThemeId = resaved.id;
          createdThemeText = freshPlan.embeddedTheme.themeText;

          freshState = resolveCurrentApplyState(ctx);
          freshThemeIds = new Set(freshState.existingThemeIds);
          freshThemeIds.add(createdThemeId.toLowerCase());
          freshPlan = materializeProfileImport(pending.decoded, ctx.controller.document, {
            existingThemeIds: freshThemeIds,
            accountMapping: pending.accountMapping,
            availableLocalAccounts: freshState.availableLocalAccounts,
            localShelfPolicy: freshState.localShelfPolicy,
            activate: pending.activateImported,
          });
          if (freshPlan.embeddedTheme && freshPlan.embeddedTheme.themeText !== createdThemeText) {
            throw new BurnFileError(
              "invalidPayload",
              "profile",
              "Layout changed concurrently while saving the imported theme. Please try again.",
            );
          }
        }

        const nextDocument = freshPlan.embeddedTheme
          ? relinkProfileThemeId(
              freshPlan.document,
              freshPlan.importedProfileId,
              freshPlan.embeddedTheme.suggestedThemeId,
              createdThemeId,
            )
          : freshPlan.document;

        ctx.controller.applyImportedDocument(nextDocument, {
          activateProfileId: pending.activateImported ? freshPlan.importedProfileId : undefined,
          announcement: `Imported profile "${pending.decoded.document.name}"`,
        });
      } catch (err) {
        await cleanupOwnedTheme(createdThemeId, ctx.deleteTheme);
        throw err;
      }

      return {
        title: `Imported profile "${pending.decoded.document.name}" and theme ${createdThemeId}.json`,
        omissions,
      };
    }

    case "tileStyle": {
      const target = pending.targetTile;
      if (!target) {
        throw new BurnFileError("invalidPayload", "tileStyle", "Choose a tile to style before importing.");
      }
      const initialPlan = materializeTileStyleImport(pending.decoded, target, ctx.controller.document);
      if (!initialPlan.widgetInstanceOverride) {
        ctx.controller.applyImportedDocument(initialPlan.document, {
          announcement: `Applied tile style "${pending.decoded.document.name}"`,
        });
        return {
          title: `Applied tile style "${pending.decoded.document.name}"`,
          omissions,
        };
      }

      const initialProfile = ctx.controller.profiles.find((item) => item.id === target.profileId);
      const baseThemeId = initialProfile?.themeRef?.themeId ?? ctx.selectedThemeId;
      const baseDoc = await ctx.readThemeJson(baseThemeId);

      // Re-validate target against current layout before persisting a new theme file.
      const preSaveState = resolveCurrentApplyState(ctx);
      const preSavePlan = materializeTileStyleImport(pending.decoded, target, ctx.controller.document);
      const baseTitle =
        preSaveState.snap.theme.available.find((t) => t.id === baseThemeId)?.title ??
        preSaveState.snap.theme.title ??
        "Default";
      const merged = buildMergedTileStyleThemeDocument(
        baseDoc,
        baseTitle,
        preSavePlan.targetWidgetId,
        preSavePlan.widgetInstanceOverride!,
        preSaveState.existingThemeIds,
      );

      const saved = await ctx.saveThemeNew(merged.desiredId, merged.document, false);
      const createdThemeId = saved.id;

      try {
        // Re-read current document after await so concurrent layout/account edits survive.
        const freshPlan = materializeTileStyleImport(pending.decoded, target, ctx.controller.document);
        const nextDocument: LayoutDocument = {
          ...freshPlan.document,
          profiles: freshPlan.document.profiles.map((item) =>
            item.id === target.profileId
              ? { ...item, themeRef: { ...item.themeRef, themeId: createdThemeId } }
              : item,
          ),
        };
        ctx.controller.applyImportedDocument(nextDocument, {
          announcement: `Applied tile style "${pending.decoded.document.name}"`,
        });
      } catch (err) {
        await cleanupOwnedTheme(createdThemeId, ctx.deleteTheme);
        throw err;
      }

      return {
        title: `Applied tile style "${pending.decoded.document.name}" (saved theme copy ${createdThemeId}.json)`,
        omissions,
      };
    }
  }
}
