/**
 * Public Burn Windows panel host integration API.
 * Isolates layout editor + Theme Studio + #57 account/group wiring from `App.svelte`.
 */

export {
  buildThemeStudioScopeCatalog,
  canonicalAccountWidgetId,
  canonicalGroupWidgetId,
  friendlyWidgetLabel,
  resolveScreenScope,
  resolveWidgetFullScope,
  resolveWidgetInstanceScope,
  resolveWidgetTypeScope,
} from "./scopes";

export {
  buildLivePanelCatalog,
  createInitialPanelDocument,
  isKnownGroupLayout,
  mapAccountIconToLayoutIcon,
  reconcileSnapshotWithDocument,
  resolveGroupMembers,
  resolveLiveWidgetDatum,
  resolveProfileThemeId,
  summarizeWidgetForClipboard,
  syncSettingsChangeToDocument,
  type ExternalMetricReading,
  type PanelExternalDataProvider,
} from "./catalog";

export { default as PanelWidgetRenderer } from "./PanelWidgetRenderer.svelte";
export { default as PanelWorkspaceHost } from "./PanelWorkspaceHost.svelte";
