import type { Snippet } from "svelte";
import type {
  LayoutDocument,
  LayoutFrame,
  LayoutScreen,
  LayoutSourceDomain,
  LayoutSourceRef,
  LayoutThemeReference,
  LayoutViewportPreset,
  LayoutWidget,
  LayoutWidgetKind,
  ShelfSemantics,
} from "../layoutEngine";
import type { ShelfItem } from "../types";

/**
 * Validated built-in styling surface tokens backed by Burn's theme CSS variables.
 * Never holds raw color literals so every widget stays 100% themeable.
 */
export type LayoutSurfaceToken =
  | "coral"
  | "mono"
  | "lavender"
  | "sky"
  | "accent"
  | "neutral"
  | "surface"
  | "raised";

export const LAYOUT_SURFACE_TOKENS: readonly LayoutSurfaceToken[] = [
  "coral",
  "mono",
  "lavender",
  "sky",
  "accent",
  "neutral",
  "surface",
  "raised",
];

/** Built-in safe icon identifiers rendered by `LayoutGlyph.svelte`. */
export type LayoutIconId =
  | "grid"
  | "gauge"
  | "flame"
  | "wallet"
  | "cpu"
  | "memory"
  | "disk"
  | "network"
  | "server"
  | "users"
  | "user"
  | "sparkles"
  | "wrench"
  | "layers"
  | "clock"
  | "bolt"
  | "chart"
  | "shelf"
  | "star"
  | "shield";

export const LAYOUT_ICON_IDS: readonly LayoutIconId[] = [
  "grid",
  "gauge",
  "flame",
  "wallet",
  "cpu",
  "memory",
  "disk",
  "network",
  "server",
  "users",
  "user",
  "sparkles",
  "wrench",
  "layers",
  "clock",
  "bolt",
  "chart",
  "shelf",
  "star",
  "shield",
];

/**
 * Strict allowlist of safe widget click actions.
 * Arbitrary shell commands, scripts, and unvalidated URLs are intentionally forbidden.
 */
export type LayoutClickActionType =
  | "none"
  | "openScreen"
  | "refreshSource"
  | "copySummary"
  | "openSettings"
  | "toggleExpanded"
  | "openKnownUrl";

export type LayoutSettingsSection = "general" | "providers" | "accounts" | "themes" | "layout";

export type LayoutKnownUrlKey =
  | "claude-console"
  | "openai-usage"
  | "cursor-billing"
  | "antigravity-docs";

export interface LayoutClickAction {
  type: LayoutClickActionType;
  /** Safe target identifier interpreted according to `type`. */
  target?: string;
}

export interface WidgetClickActionEvent {
  widget: LayoutWidget;
  action: LayoutClickAction;
  /** Resolved safe HTTPS URL when `action.type === "openKnownUrl"`. */
  resolvedUrl?: string;
}

export type WidgetDensityOption = "comfortable" | "compact" | "minimal";

/** Display options stored inside `LayoutWidget.options`. */
export interface WidgetDisplayOptions {
  icon?: LayoutIconId;
  subtitle?: string;
  density: WidgetDensityOption;
  showProgress: boolean;
  showReset: boolean;
  showBadge: boolean;
  showSparkline: boolean;
  showHeader: boolean;
}

export interface LayoutMetricOption {
  id: string;
  label: string;
  description?: string;
}

export interface LayoutSourceOption {
  domain: LayoutSourceDomain;
  targetId: string;
  label: string;
  description?: string;
  defaultIcon: LayoutIconId;
  defaultSurfaceToken: LayoutSurfaceToken;
  metrics: readonly LayoutMetricOption[];
}

export type WidgetLibraryCategory =
  | "Providers"
  | "Accounts"
  | "Usage & Spend"
  | "System & Proxy"
  | "Tools & Custom";

export const WIDGET_LIBRARY_CATEGORIES: readonly WidgetLibraryCategory[] = [
  "Providers",
  "Accounts",
  "Usage & Spend",
  "System & Proxy",
  "Tools & Custom",
];

export interface WidgetLibraryTemplate {
  id: string;
  category: WidgetLibraryCategory;
  kind: LayoutWidgetKind;
  title: string;
  description: string;
  icon: LayoutIconId;
  surfaceToken: LayoutSurfaceToken;
  source: LayoutSourceRef;
  defaultSize: { w: number; h: number };
  tags: readonly string[];
  defaultOptions?: Partial<WidgetDisplayOptions>;
  defaultClickAction?: LayoutClickAction;
}

/** Synthetic or host-provided metric preview for fallback widget rendering. */
export interface WidgetSyntheticDatum {
  primaryValue: string;
  primaryLabel: string;
  secondaryValue?: string;
  secondaryLabel?: string;
  badge?: string;
  plan?: string;
  progress?: number;
  resetLabel?: string;
  sparkline?: readonly number[];
  status?: "normal" | "warn" | "full";
}

export interface LayoutDataCatalog {
  sources: readonly LayoutSourceOption[];
  templates: readonly WidgetLibraryTemplate[];
  surfaceTokens: readonly {
    token: LayoutSurfaceToken;
    label: string;
    usesInkVar: boolean;
  }[];
  icons: readonly { id: LayoutIconId; label: string }[];
  /** Optional host data resolver used by the fallback renderer when no custom snippet is passed. */
  resolvePreviewDatum?: (widget: LayoutWidget) => WidgetSyntheticDatum;
}

export interface PanelWidthPreset {
  id: LayoutViewportPreset;
  label: string;
  width: number;
  columns: number;
}

/** Editor workspace preferences persisted alongside the canonical LayoutDocument. */
export interface LayoutWorkspacePreferences {
  panelWidth: number;
  hiddenScreenIdsByProfile: Record<string, string[]>;
  defaultScreenIdByProfile: Record<string, string>;
  defaultProfileId?: string;
}

export interface PersistedLayoutEnvelope {
  envelopeVersion: 1;
  layoutJson: string;
  preferences: LayoutWorkspacePreferences;
  updatedAt: number;
}

export interface LayoutLoadDiagnostics {
  source: "persisted" | "legacy" | "default";
  recoveredFromError?: string;
  warnings: string[];
}

export interface LayoutLoadResult {
  document: LayoutDocument;
  preferences: LayoutWorkspacePreferences;
  diagnostics: LayoutLoadDiagnostics;
}

export interface LayoutPersistenceAdapter {
  load(): LayoutLoadResult | null;
  save(document: LayoutDocument, preferences: LayoutWorkspacePreferences): void;
  clear?(): void;
}

export interface WidgetRenderContext {
  widget: LayoutWidget;
  /** Responsive projected frame in active viewport columns. */
  frame: LayoutFrame;
  /** Canonical 12-column frame in the document. */
  canonicalFrame: LayoutFrame;
  viewportColumns: number;
  surfaceToken: LayoutSurfaceToken;
  usesInkVar: boolean;
  themeRef?: LayoutThemeReference;
  display: WidgetDisplayOptions;
  clickAction: LayoutClickAction;
  editing: boolean;
  selected: boolean;
  compact: boolean;
  datum: WidgetSyntheticDatum;
  onTriggerAction: () => void;
}

export interface ShelfRenderContext {
  screen: LayoutScreen;
  shelf: ShelfSemantics;
  panelWidth: number;
  editing: boolean;
  items: readonly ShelfItem[];
  onUpdateShelf: (mutate: (shelf: ShelfSemantics) => void) => void;
}

export type WidgetContentSnippet = Snippet<[WidgetRenderContext]>;
export type ShelfContentSnippet = Snippet<[ShelfRenderContext]>;
