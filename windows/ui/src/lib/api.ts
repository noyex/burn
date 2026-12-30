// Talks to the Rust side. In a plain browser (`npm run dev` without Tauri) it serves demo data
// instead, so the UI can be built and screenshotted anywhere: `?demo=loading|signedOut|empty|emptyShelf|bar`,
// `?theme=terminal` for a built-in theme.

import { convertFileSrc, invoke } from "@tauri-apps/api/core";
import type {
  AccountSettings,
  BarConfig,
  Period,
  SavedImage,
  SavedTheme,
  Settings,
  Snapshot,
  ThemeLook,
  ThemePreviewState,
  ThemeScopeContext,
  ThemeStudioMeta,
} from "./types";
import type { SystemRequest, SystemSnapshot } from "./systemMetrics";
import { resolveScopedLook } from "./themeScope.svelte";
import { theme } from "./theme.svelte";
import type { ThemeDocument } from "./themeStudio";

const inTauri = typeof window !== "undefined" && "__TAURI_INTERNALS__" in window;
const loadDemo = () => import("./demo");

type Listener = (s: Snapshot) => void;

export async function getState(): Promise<Snapshot> {
  if (!inTauri) {
    const params = new URLSearchParams(location.search);
    const { demoSnapshot } = await loadDemo();
    return demoSnapshot(params.get("demo"), undefined, params.get("theme"), params.get("proxy"));
  }
  return invoke<Snapshot>("get_state");
}

export async function onState(f: Listener): Promise<void> {
  if (!inTauri) return;
  const { listen } = await import("@tauri-apps/api/event");
  await listen<Snapshot>("state", (e) => f(e.payload));
}

/** `shown` runs every time the panel opens, `hidden` when it closes. */
export async function onPanel(shown: () => void, hidden: () => void): Promise<void> {
  if (!inTauri) {
    shown();
    return;
  }
  const { listen } = await import("@tauri-apps/api/event");
  await listen("panel-shown", shown);
  await listen("panel-hidden", hidden);
  // The panel may have opened before the page was listening.
  if (await invoke<boolean>("panel_visible")) shown();
}

async function call(cmd: string, args?: Record<string, unknown>): Promise<void> {
  if (!inTauri) return;
  await invoke(cmd, args);
}

async function ask<T>(cmd: string, args: Record<string, unknown> | undefined, fallback: T): Promise<T> {
  if (!inTauri) return fallback;
  return invoke<T>(cmd, args);
}

export const setPeriod = (period: Period) => call("set_period", { period });
export const hidePanel = () => call("hide_panel");
export const contentResized = (width: number, height: number) => call("content_resized", { width, height });
export const setSettings = (settings: Settings) => call("set_settings", { settings });
export const setAccountSettings = (settings: AccountSettings) => call("set_account_settings", { settings });
export const setBarConfig = (config: BarConfig) => call("set_bar_config", { config });
export const setLaunchAtLogin = (on: boolean) => call("set_launch_at_login", { on });
/** Turns a theme on by its file name; null is the built-in look. */
export const setTheme = (name: string | null) => call("set_theme", { name });
export const openThemesFolder = () => call("open_themes_folder");

/** Reads raw JSON of an existing user or built-in theme, or `{}` for Default. */
export async function readThemeJson(id: string | null): Promise<ThemeDocument> {
  if (!inTauri) return (await loadDemo()).demoReadThemeJson(id);
  return invoke<ThemeDocument>("read_theme_json", { id });
}

/** Parses an unsaved draft JSON document for live preview and diagnostics without writing to disk. */
export async function previewThemeJson(document: ThemeDocument, baseId: string | null = null): Promise<ThemePreviewState> {
  if (!inTauri) return (await loadDemo()).demoPreviewThemeJson(document);
  return invoke<ThemePreviewState>("preview_theme_json", { document, baseId });
}

/** Saves a theme JSON as a brand-new user file without ever overwriting existing files. */
export async function saveThemeNew(desiredId: string, document: ThemeDocument, select = true): Promise<SavedTheme> {
  if (!inTauri) return (await loadDemo()).demoSaveThemeNew(desiredId, document, select);
  return invoke<SavedTheme>("save_theme_new", { desiredId, document, select });
}

/** Rolls back a theme newly created during this session if a multi-step import fails. */
export async function deleteCreatedTheme(id: string): Promise<void> {
  if (!inTauri) {
    (await loadDemo()).demoDeleteTheme(id);
    return;
  }
  await invoke<void>("delete_created_theme", { id });
}

/** Duplicates a built-in, user, or Default theme into a new user JSON file without overwriting. */
export async function duplicateTheme(
  sourceId: string | null,
  desiredName?: string,
  select = true,
): Promise<SavedTheme> {
  if (!inTauri) return (await loadDemo()).demoDuplicateTheme(sourceId, desiredName);
  return invoke<SavedTheme>("duplicate_theme", { sourceId, desiredName: desiredName ?? null, select });
}

/** Saves a local PNG/JPEG image into the user themes folder without overwriting existing files. */
export async function saveThemeImage(fileName: string, dataBase64: string, previewDataUrl?: string): Promise<SavedImage> {
  if (!inTauri) return (await loadDemo()).demoSaveThemeImage(fileName, previewDataUrl ?? `data:image/png;base64,${dataBase64}`);
  return invoke<SavedImage>("save_theme_image", { fileName, dataBase64 });
}

/** Lists installed system fonts and user background images for Theme Studio pickers. */
export async function getThemeStudioMeta(): Promise<ThemeStudioMeta> {
  if (!inTauri) return (await loadDemo()).demoStudioMeta();
  return invoke<ThemeStudioMeta>("get_theme_studio_meta");
}

/** Resolves the active theme for a specific screen / widget-type / widget-instance scope. */
export async function resolveThemeScope(scope: ThemeScopeContext): Promise<ThemeLook> {
  if (!inTauri) return resolveScopedLook(theme.look, scope).look;
  return invoke<ThemeLook>("resolve_theme_scope", {
    screen: scope.screen ?? null,
    widgetType: scope.widgetType ?? null,
    widgetInstance: scope.widgetInstance ?? null,
  });
}
export const quit = () => call("quit");
export const installUpdate = () => call("install_update");
export const isTauri = inTauri;
/** One path goes on the clipboard as image and file, several as files. Resolves whether it worked. */
export const shelfCopy = (paths: string[]) => ask<boolean>("shelf_copy", { paths }, true);
/** Deletes the given screenshots, or all of them without `paths`. */
export const shelfDelete = (paths?: string[]) => call("shelf_delete", paths ? { paths } : undefined);
/** Copies an image of the current period's spend. Resolves whether it worked. */
/** Copies an image of `period`'s spend (the one on screen, even before its numbers arrive). */
export const shareCopy = (period: Period) => ask<boolean>("share_copy", { period }, true);
/** Samples only the requested Windows system metrics while the panel is open; returns null outside Tauri. */
export const sampleSystem = (request: SystemRequest) =>
  ask<SystemSnapshot | null>("sample_system", { request }, null);
/** Resets Windows rate-counter baselines when system widgets stop sampling. */
export const resetSystemMetrics = () => call("reset_system_metrics");
/** URL the webview can load a local file from (the shelf folder is allowed by the asset protocol). */
export const fileUrl = (path: string) => convertFileSrc(path);

/** Safe bounded payload returned by native `.burn` file open/picker commands. */
export interface BurnFilePayload {
  fileName: string;
  content: string | null;
  error: string | null;
}

export interface BurnSaveResult {
  fileName: string;
}

/** Drains the next OS-opened `.burn` file queued at launch or via single-instance double-click. */
export async function takePendingBurnFile(): Promise<BurnFilePayload | null> {
  if (!inTauri) return null;
  return invoke<BurnFilePayload | null>("take_pending_burn_file");
}

/** Subscribes to OS `.burn` double-click events forwarded while Burn is already running. */
export async function onBurnFileOpened(handler: () => void): Promise<() => void> {
  if (!inTauri) return () => {};
  const { listen } = await import("@tauri-apps/api/event");
  const unlisten = await listen("burn-file-opened", () => handler());
  return unlisten;
}

/** Opens the native OS `.burn` file picker (returns null when cancelled or outside Tauri). */
export async function pickBurnFile(): Promise<BurnFilePayload | null> {
  if (!inTauri) return null;
  return invoke<BurnFilePayload | null>("pick_burn_file");
}

/** Opens the native OS Save dialog and writes `.burn` text safely (falls back to download outside Tauri). */
export async function saveBurnFile(suggestedName: string, content: string): Promise<BurnSaveResult | null> {
  if (inTauri) {
    return invoke<BurnSaveResult | null>("save_burn_file", { suggestedName, content });
  }
  const fileName = suggestedName.toLowerCase().endsWith(".burn") ? suggestedName : `${suggestedName}.burn`;
  const blob = new Blob([content], { type: "application/vnd.burn+json" });
  const url = URL.createObjectURL(blob);
  const a = document.createElement("a");
  a.href = url;
  a.download = fileName;
  a.click();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
  return { fileName };
}
