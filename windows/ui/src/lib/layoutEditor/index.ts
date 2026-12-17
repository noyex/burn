/**
 * Public integration API for Burn 2.0 Windows interactive layout editor & viewing canvas.
 *
 * Designed for drop-in host integration without touching existing App/Usage/Settings entrypoints:
 * 1. Create a controller with `createLayoutEditorController({ persistence, legacySettings, catalog })`.
 * 2. Mount `<LayoutWorkspace {controller} {renderWidget} {renderShelf} {onWidgetAction} {onContentResize} />`.
 * 3. Provide custom `renderWidget` / `renderShelf` Svelte 5 snippets to wire live provider/usage/shelf cards.
 */

export {
  LayoutEditorController,
  createLayoutEditorController,
  type LayoutEditorControllerOptions,
  type WidgetConfigPatch,
} from "./store.svelte";

export {
  DEFAULT_LAYOUT_STORAGE_KEY,
  createDefaultWorkspacePreferences,
  createLocalStorageLayoutAdapter,
  createMemoryLayoutAdapter,
  loadLayoutState,
  normalizeWorkspacePreferences,
  parsePersistedLayoutString,
  serializePersistedLayout,
  type SafeLayoutLoadOptions,
  type StorageLike,
} from "./persistence";

export {
  DEFAULT_ICON_OPTIONS,
  DEFAULT_SOURCES,
  DEFAULT_SURFACE_TOKEN_OPTIONS,
  DEFAULT_WIDGET_TEMPLATES,
  createDefaultDataCatalog,
  filterWidgetTemplates,
  findSourceOption,
  resolveScreenIcon,
  resolveSyntheticWidgetDatum,
} from "./catalog";

export {
  CLICK_ACTION_OPTIONS,
  KNOWN_SAFE_URLS,
  SETTINGS_SECTION_OPTIONS,
  buildWidgetClickEvent,
  readDisplayOptions,
  resolveKnownUrl,
  sanitizeClickAction,
  sanitizeSurfaceToken,
  surfaceTokenUsesInkVar,
  writeClickActionToOptions,
  writeDisplayOptions,
} from "./actions";

export {
  DEFAULT_PANEL_WIDTH,
  MAX_PANEL_WIDTH,
  MIN_PANEL_WIDTH,
  PANEL_WIDTH_PRESETS,
  canvasHeightPx,
  clampPanelWidth,
  computeGridMetrics,
  deltaToCanonicalSize,
  frameToPixels,
  isNarrowViewport,
  placementForWidget,
  pointerToCanonicalPosition,
  rowUnitPx,
  viewportColumnsForWidth,
  viewportPresetForWidth,
  type GridMetrics,
  type ResizeAxis,
} from "./geometry";

export {
  LAYOUT_ICON_IDS,
  LAYOUT_SURFACE_TOKENS,
  WIDGET_LIBRARY_CATEGORIES,
  type LayoutClickAction,
  type LayoutClickActionType,
  type LayoutDataCatalog,
  type LayoutIconId,
  type LayoutKnownUrlKey,
  type LayoutLoadDiagnostics,
  type LayoutLoadResult,
  type LayoutMetricOption,
  type LayoutPersistenceAdapter,
  type LayoutSettingsSection,
  type LayoutSourceOption,
  type LayoutSurfaceToken,
  type LayoutWorkspacePreferences,
  type PanelWidthPreset,
  type PersistedLayoutEnvelope,
  type ShelfContentSnippet,
  type ShelfRenderContext,
  type WidgetClickActionEvent,
  type WidgetContentSnippet,
  type WidgetDensityOption,
  type WidgetDisplayOptions,
  type WidgetLibraryCategory,
  type WidgetLibraryTemplate,
  type WidgetRenderContext,
  type WidgetSyntheticDatum,
} from "./types";

export { default as LayoutWorkspace } from "./components/LayoutWorkspace.svelte";
export { default as LayoutCanvas } from "./components/LayoutCanvas.svelte";
export { default as DefaultWidgetContent } from "./components/DefaultWidgetContent.svelte";
export { default as ShelfPreservedView } from "./components/ShelfPreservedView.svelte";
export { default as WidgetLibraryDrawer } from "./components/WidgetLibraryDrawer.svelte";
export { default as WidgetInspectorDrawer } from "./components/WidgetInspectorDrawer.svelte";
export { default as ScreenProfileDrawer } from "./components/ScreenProfileDrawer.svelte";
export { default as LayoutGlyph } from "./components/LayoutGlyph.svelte";
