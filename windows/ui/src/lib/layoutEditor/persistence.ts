import {
  LayoutError,
  convertLegacyLayout,
  createDefaultLayoutDocument,
  decodeNormalizedLayoutDocument,
  encodeLayoutDocument,
  snapshotFromLegacySettings,
  type LayoutDocument,
  type LegacyLayoutPlatform,
  type LegacyLayoutSnapshot,
} from "../layoutEngine";
import type { ProviderId, Settings, ThemeState } from "../types";
import { DEFAULT_PANEL_WIDTH, clampPanelWidth } from "./geometry";
import type {
  LayoutLoadResult,
  LayoutPersistenceAdapter,
  LayoutWorkspacePreferences,
  PersistedLayoutEnvelope,
} from "./types";

export const DEFAULT_LAYOUT_STORAGE_KEY = "burn.layoutEditor.v1";

export interface StorageLike {
  getItem(key: string): string | null;
  setItem(key: string, value: string): void;
  removeItem(key: string): void;
}

export function createDefaultWorkspacePreferences(
  document: LayoutDocument,
  panelWidth = DEFAULT_PANEL_WIDTH,
): LayoutWorkspacePreferences {
  const defaultScreenIdByProfile: Record<string, string> = {};
  const hiddenScreenIdsByProfile: Record<string, string[]> = {};
  for (const profile of document.profiles) {
    defaultScreenIdByProfile[profile.id] = profile.activeScreenId;
    hiddenScreenIdsByProfile[profile.id] = [];
  }
  return {
    panelWidth: clampPanelWidth(panelWidth),
    hiddenScreenIdsByProfile,
    defaultScreenIdByProfile,
    defaultProfileId: document.activeProfileId,
  };
}

/**
 * Ensures preferences stay strictly consistent with `document`:
 * - clamps panel width
 * - removes stale profile/screen references
 * - guarantees at least one visible screen per profile
 * - guarantees valid default profile and default screen IDs
 */
export function normalizeWorkspacePreferences(
  prefs: Partial<LayoutWorkspacePreferences> | undefined,
  document: LayoutDocument,
): LayoutWorkspacePreferences {
  const panelWidth = clampPanelWidth(prefs?.panelWidth ?? DEFAULT_PANEL_WIDTH);
  const profileIds = new Set(document.profiles.map((p) => p.id));

  const defaultProfileId =
    prefs?.defaultProfileId && profileIds.has(prefs.defaultProfileId)
      ? prefs.defaultProfileId
      : document.activeProfileId;

  const hiddenScreenIdsByProfile: Record<string, string[]> = {};
  const defaultScreenIdByProfile: Record<string, string> = {};

  for (const profile of document.profiles) {
    const validScreenIds = new Set(profile.screens.map((s) => s.id));
    const rawHidden = prefs?.hiddenScreenIdsByProfile?.[profile.id] ?? [];
    const hidden = Array.from(new Set(rawHidden.filter((id) => validScreenIds.has(id))));

    const rawDefault = prefs?.defaultScreenIdByProfile?.[profile.id];
    let defaultScreenId =
      rawDefault && validScreenIds.has(rawDefault) ? rawDefault : profile.activeScreenId;

    // Never allow all screens in a profile to be hidden at once.
    if (hidden.length >= profile.screens.length && profile.screens.length > 0) {
      const keepId = validScreenIds.has(defaultScreenId) ? defaultScreenId : profile.screens[0].id;
      hiddenScreenIdsByProfile[profile.id] = hidden.filter((id) => id !== keepId);
    } else {
      hiddenScreenIdsByProfile[profile.id] = hidden;
    }

    const hiddenSet = new Set(hiddenScreenIdsByProfile[profile.id]);
    if (hiddenSet.has(defaultScreenId)) {
      const firstVisible = profile.screens.find((s) => !hiddenSet.has(s.id));
      if (firstVisible) defaultScreenId = firstVisible.id;
    }
    defaultScreenIdByProfile[profile.id] = defaultScreenId;
  }

  return {
    panelWidth,
    hiddenScreenIdsByProfile,
    defaultScreenIdByProfile,
    defaultProfileId,
  };
}

export function serializePersistedLayout(
  document: LayoutDocument,
  preferences: LayoutWorkspacePreferences,
): string {
  const normalizedPrefs = normalizeWorkspacePreferences(preferences, document);
  const envelope: PersistedLayoutEnvelope = {
    envelopeVersion: 1,
    layoutJson: encodeLayoutDocument(document, false),
    preferences: normalizedPrefs,
    updatedAt: Date.now(),
  };
  return JSON.stringify(envelope);
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

/**
 * Parses either a `PersistedLayoutEnvelope` JSON string or a standalone portable `LayoutDocument` JSON string.
 * Throws `LayoutError` if malformed or unsupported schema version.
 */
export function parsePersistedLayoutString(raw: string): {
  document: LayoutDocument;
  preferences: LayoutWorkspacePreferences;
  warnings: string[];
} {
  let parsed: unknown;
  try {
    parsed = JSON.parse(raw);
  } catch (err) {
    throw new LayoutError("invalidJSON", err instanceof Error ? err.message : String(err));
  }
  if (!isRecord(parsed)) {
    throw new LayoutError("invalidJSON", "Persisted layout payload must be an object.");
  }

  const warnings: string[] = [];

  if (typeof parsed.layoutJson === "string") {
    const document = decodeNormalizedLayoutDocument(parsed.layoutJson);
    const rawPrefs = isRecord(parsed.preferences)
      ? (parsed.preferences as Partial<LayoutWorkspacePreferences>)
      : undefined;
    if (parsed.envelopeVersion !== 1) {
      warnings.push("Normalized persisted layout envelope metadata.");
    }
    return {
      document,
      preferences: normalizeWorkspacePreferences(rawPrefs, document),
      warnings,
    };
  }

  // Direct portable LayoutDocument JSON (for example imported from macOS Burn).
  const document = decodeNormalizedLayoutDocument(raw);
  return {
    document,
    preferences: createDefaultWorkspacePreferences(document),
    warnings,
  };
}

export interface SafeLayoutLoadOptions {
  adapter?: LayoutPersistenceAdapter | null;
  legacySettings?: Settings;
  legacyConnectedProviders?: ProviderId[];
  legacyTheme?: Pick<ThemeState, "selected">;
  legacySnapshot?: LegacyLayoutSnapshot;
  platform?: LegacyLayoutPlatform;
  /** Optional initial panel width when creating from defaults/legacy. */
  defaultPanelWidth?: number;
}

/**
 * Safely loads persisted layout state with automatic fallback to legacy settings conversion
 * and factory defaults. Never throws on corrupted persisted storage.
 */
export function loadLayoutState(options: SafeLayoutLoadOptions = {}): LayoutLoadResult {
  const warnings: string[] = [];
  let recoveredFromError: string | undefined;

  if (options.adapter) {
    try {
      const loaded = options.adapter.load();
      if (loaded) {
        const preferences = normalizeWorkspacePreferences(loaded.preferences, loaded.document);
        return {
          document: loaded.document,
          preferences,
          diagnostics: {
            ...loaded.diagnostics,
            warnings: [...loaded.diagnostics.warnings],
          },
        };
      }
    } catch (err) {
      recoveredFromError = err instanceof Error ? err.message : String(err);
      warnings.push(`Recovered from persisted layout error: ${recoveredFromError}`);
    }
  }

  if (options.legacySettings) {
    try {
      const snapshot = snapshotFromLegacySettings(options.legacySettings, {
        connectedProviders: options.legacyConnectedProviders,
        theme: options.legacyTheme,
      });
      const document = convertLegacyLayout(snapshot);
      const initialWidth =
        options.defaultPanelWidth ?? (options.legacySettings.shelfExpanded && options.legacySettings.tab === "shelf" ? 644 : DEFAULT_PANEL_WIDTH);
      return {
        document,
        preferences: createDefaultWorkspacePreferences(document, initialWidth),
        diagnostics: {
          source: "legacy",
          ...(recoveredFromError ? { recoveredFromError } : {}),
          warnings,
        },
      };
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      warnings.push(`Legacy settings conversion fell back to defaults: ${msg}`);
    }
  }

  if (options.legacySnapshot) {
    try {
      const document = convertLegacyLayout(options.legacySnapshot);
      return {
        document,
        preferences: createDefaultWorkspacePreferences(document, options.defaultPanelWidth),
        diagnostics: {
          source: "legacy",
          ...(recoveredFromError ? { recoveredFromError } : {}),
          warnings,
        },
      };
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      warnings.push(`Legacy snapshot conversion fell back to defaults: ${msg}`);
    }
  }

  const document = createDefaultLayoutDocument(options.platform ?? "windows");
  return {
    document,
    preferences: createDefaultWorkspacePreferences(document, options.defaultPanelWidth),
    diagnostics: {
      source: "default",
      ...(recoveredFromError ? { recoveredFromError } : {}),
      warnings,
    },
  };
}

export function createLocalStorageLayoutAdapter(
  storageKey = DEFAULT_LAYOUT_STORAGE_KEY,
  storage?: StorageLike | null,
): LayoutPersistenceAdapter {
  const resolveStorage = (): StorageLike | null => {
    if (storage !== undefined) return storage;
    try {
      if (typeof globalThis !== "undefined" && "localStorage" in globalThis && globalThis.localStorage) {
        return globalThis.localStorage;
      }
    } catch {
      return null;
    }
    return null;
  };

  return {
    load(): LayoutLoadResult | null {
      const store = resolveStorage();
      if (!store) return null;
      const raw = store.getItem(storageKey);
      if (!raw) return null;
      const parsed = parsePersistedLayoutString(raw);
      return {
        document: parsed.document,
        preferences: parsed.preferences,
        diagnostics: { source: "persisted", warnings: parsed.warnings },
      };
    },
    save(document: LayoutDocument, preferences: LayoutWorkspacePreferences): void {
      const store = resolveStorage();
      if (!store) return;
      store.setItem(storageKey, serializePersistedLayout(document, preferences));
    },
    clear(): void {
      const store = resolveStorage();
      store?.removeItem(storageKey);
    },
  };
}

export function createMemoryLayoutAdapter(initialRaw?: string | null): LayoutPersistenceAdapter & {
  readRaw(): string | null;
} {
  let payload: string | null = initialRaw ?? null;
  return {
    load(): LayoutLoadResult | null {
      if (!payload) return null;
      const parsed = parsePersistedLayoutString(payload);
      return {
        document: parsed.document,
        preferences: parsed.preferences,
        diagnostics: { source: "persisted", warnings: parsed.warnings },
      };
    },
    save(document: LayoutDocument, preferences: LayoutWorkspacePreferences): void {
      payload = serializePersistedLayout(document, preferences);
    },
    clear(): void {
      payload = null;
    },
    readRaw(): string | null {
      return payload;
    },
  };
}
