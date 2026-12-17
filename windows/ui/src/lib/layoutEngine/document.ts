/** Constants for the portable Burn 2.0 layout document format. */
export const LAYOUT_SCHEMA_VERSION = 1;
export const LAYOUT_GRID_COLUMNS = 12;

export type LayoutScreenKind = "grid" | "shelf";
export type LayoutBuiltInRole = "dashboard" | "usage" | "system" | "shelf";
export type LayoutPackingMode = "vertical" | "none";
export type LayoutRowUnit = "standard" | "compact";
export type LayoutThemeAppearance = "system" | "light" | "dark";

export type LayoutSourceDomain =
  | "provider"
  | "account"
  | "accountGroup"
  | "usage"
  | "spend"
  | "proxy"
  | "system"
  | "tools";

export const LAYOUT_SOURCE_DOMAINS: readonly LayoutSourceDomain[] = [
  "provider",
  "account",
  "accountGroup",
  "usage",
  "spend",
  "proxy",
  "system",
  "tools",
];

export type LayoutWidgetKind =
  | "providerCard"
  | "providerTile"
  | "accountCard"
  | "accountGroupSummary"
  | "usageBreakdown"
  | "spendSummary"
  | "proxyStatus"
  | "resourceMetric"
  | "resourceOverview"
  | "toolLauncher"
  | "shelfPreview"
  | "custom";

export const LAYOUT_WIDGET_KINDS: readonly LayoutWidgetKind[] = [
  "providerCard",
  "providerTile",
  "accountCard",
  "accountGroupSummary",
  "usageBreakdown",
  "spendSummary",
  "proxyStatus",
  "resourceMetric",
  "resourceOverview",
  "toolLauncher",
  "shelfPreview",
  "custom",
];

export interface LayoutGridConfig {
  columns: number;
  packing: LayoutPackingMode;
  rowUnit: LayoutRowUnit;
}

/** Preserved semantics for Burn's Shelf screenshot screen. */
export interface ShelfSemantics {
  expanded: boolean;
  compactColumns: number;
  expandedColumns: number;
  /** Days to keep screenshots; 0 keeps them until cleared. */
  retentionDays: number;
  captureEnabled: boolean;
  showFooterActions: boolean;
}

export const DEFAULT_SHELF_SEMANTICS: Readonly<ShelfSemantics> = {
  expanded: false,
  compactColumns: 2,
  expandedColumns: 4,
  retentionDays: 7,
  captureEnabled: true,
  showFooterActions: true,
};

/** Opaque reference to a theme or themed surface token. Never stores literal colors. */
export interface LayoutThemeReference {
  themeId?: string;
  appearance?: LayoutThemeAppearance;
  surfaceToken?: string;
}

/** Opaque reference to the backing data source of a widget. */
export interface LayoutSourceRef {
  domain: LayoutSourceDomain;
  targetId: string;
  scope?: string;
  qualifier?: string;
}

export interface LayoutFrame {
  x: number;
  y: number;
  w: number;
  h: number;
}

export interface LayoutSizeConstraints {
  minW: number;
  minH: number;
  maxW?: number;
  maxH?: number;
}

export type LayoutOptionValue = string | number | boolean | string[];

export interface LayoutWidget {
  /** Independent stable instance ID; multiple widgets may reference the same `source`. */
  id: string;
  kind: LayoutWidgetKind;
  title?: string;
  source: LayoutSourceRef;
  frame: LayoutFrame;
  constraints?: LayoutSizeConstraints;
  hidden: boolean;
  locked: boolean;
  themeRef?: LayoutThemeReference;
  options?: Record<string, LayoutOptionValue>;
}

export interface LayoutWidgetGroup {
  id: string;
  name: string;
  widgetIds: string[];
  collapsed: boolean;
  themeRef?: LayoutThemeReference;
}

export interface LayoutScreen {
  id: string;
  name: string;
  kind: LayoutScreenKind;
  builtInRole?: LayoutBuiltInRole;
  icon?: string;
  themeRef?: LayoutThemeReference;
  grid: LayoutGridConfig;
  widgets: LayoutWidget[];
  groups: LayoutWidgetGroup[];
  shelf?: ShelfSemantics;
}

export interface LayoutProfile {
  id: string;
  name: string;
  activeScreenId: string;
  themeRef?: LayoutThemeReference;
  screens: LayoutScreen[];
}

export interface LayoutDocument {
  schemaVersion: number;
  documentId: string;
  activeProfileId: string;
  profiles: LayoutProfile[];
}

export type LayoutViewportPreset = "compact" | "regular" | "wide";

export const LAYOUT_VIEWPORT_COLUMNS: Record<LayoutViewportPreset, number> = {
  compact: 4,
  regular: 6,
  wide: 12,
};

export interface LayoutPlacement {
  widgetId: string;
  frame: LayoutFrame;
}

export interface LayoutResponsiveResult {
  columns: number;
  totalRows: number;
  placements: LayoutPlacement[];
  hiddenWidgetIds: string[];
}

export interface LayoutValidationIssue {
  code: string;
  path: string;
  message: string;
}

export type LayoutErrorCode =
  | "unsupportedSchemaVersion"
  | "invalidJSON"
  | "profileNotFound"
  | "screenNotFound"
  | "widgetNotFound"
  | "groupNotFound"
  | "duplicateId"
  | "emptyProfiles"
  | "emptyScreens"
  | "incompatibleScreenKind"
  | "widgetLocked"
  | "invalidGroupMembers"
  | "invalidName";

export class LayoutError extends Error {
  readonly code: LayoutErrorCode;

  constructor(code: LayoutErrorCode, message: string) {
    super(message);
    this.name = "LayoutError";
    this.code = code;
  }
}

export const DEFAULT_WIDGET_CONSTRAINTS: Record<LayoutWidgetKind, Readonly<LayoutSizeConstraints>> = {
  providerCard: { minW: 3, minH: 1 },
  providerTile: { minW: 3, minH: 2 },
  accountCard: { minW: 3, minH: 1 },
  accountGroupSummary: { minW: 4, minH: 2 },
  usageBreakdown: { minW: 4, minH: 2 },
  spendSummary: { minW: 4, minH: 2 },
  proxyStatus: { minW: 3, minH: 1 },
  resourceMetric: { minW: 2, minH: 1 },
  resourceOverview: { minW: 6, minH: 1 },
  toolLauncher: { minW: 2, minH: 1 },
  shelfPreview: { minW: 4, minH: 2 },
  custom: { minW: 2, minH: 1 },
};

export const DEFAULT_WIDGET_SIZE: Record<LayoutWidgetKind, Readonly<{ w: number; h: number }>> = {
  providerCard: { w: 6, h: 2 },
  providerTile: { w: 6, h: 2 },
  accountCard: { w: 6, h: 2 },
  accountGroupSummary: { w: 6, h: 2 },
  usageBreakdown: { w: 12, h: 3 },
  spendSummary: { w: 12, h: 2 },
  proxyStatus: { w: 6, h: 2 },
  resourceMetric: { w: 4, h: 2 },
  resourceOverview: { w: 12, h: 2 },
  toolLauncher: { w: 4, h: 1 },
  shelfPreview: { w: 6, h: 3 },
  custom: { w: 4, h: 2 },
};

export function framesIntersect(a: LayoutFrame, b: LayoutFrame): boolean {
  return a.x < b.x + b.w && a.x + a.w > b.x && a.y < b.y + b.h && a.y + a.h > b.y;
}

export function isThemeReferenceEmpty(ref: LayoutThemeReference | undefined): boolean {
  if (!ref) return true;
  return ref.themeId == null && ref.appearance == null && ref.surfaceToken == null;
}

/** Recursively sorts object keys and omits `undefined` entries so JSON output matches Swift's `.sortedKeys`. */
function canonicalizeForJson(value: unknown): unknown {
  if (Array.isArray(value)) {
    return value.map(canonicalizeForJson);
  }
  if (value !== null && typeof value === "object") {
    const record = value as Record<string, unknown>;
    const sorted: Record<string, unknown> = {};
    for (const key of Object.keys(record).sort()) {
      const entry = record[key];
      if (entry !== undefined) {
        sorted[key] = canonicalizeForJson(entry);
      }
    }
    return sorted;
  }
  return value;
}

export function encodeLayoutDocument(document: LayoutDocument, pretty = true): string {
  const canonical = canonicalizeForJson(document);
  return JSON.stringify(canonical, null, pretty ? 2 : 0);
}

const VALID_SCREEN_KINDS = new Set<string>(["grid", "shelf"]);
const VALID_ROLES = new Set<string>(["dashboard", "usage", "system", "shelf"]);
const VALID_PACKING = new Set<string>(["vertical", "none"]);
const VALID_ROW_UNITS = new Set<string>(["standard", "compact"]);
const VALID_APPEARANCES = new Set<string>(["system", "light", "dark"]);
const VALID_DOMAINS = new Set<string>(LAYOUT_SOURCE_DOMAINS);
const VALID_WIDGET_KINDS = new Set<string>(LAYOUT_WIDGET_KINDS);

function isRecord(value: unknown): value is Record<string, unknown> {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function expectString(value: unknown, path: string): string {
  if (typeof value !== "string") {
    throw new LayoutError("invalidJSON", `${path} must be a string.`);
  }
  return value;
}

function expectOptionalString(value: unknown, path: string): string | undefined {
  if (value === undefined || value === null) return undefined;
  return expectString(value, path);
}

function expectInteger(value: unknown, path: string): number {
  if (typeof value !== "number" || !Number.isInteger(value)) {
    throw new LayoutError("invalidJSON", `${path} must be an integer.`);
  }
  return value;
}

function expectBoolean(value: unknown, path: string): boolean {
  if (typeof value !== "boolean") {
    throw new LayoutError("invalidJSON", `${path} must be a boolean.`);
  }
  return value;
}

function parseThemeRef(raw: unknown, path: string): LayoutThemeReference | undefined {
  if (raw === undefined || raw === null) return undefined;
  if (!isRecord(raw)) throw new LayoutError("invalidJSON", `${path} must be an object.`);
  const out: LayoutThemeReference = {};
  const themeId = expectOptionalString(raw.themeId, `${path}.themeId`);
  if (themeId !== undefined) out.themeId = themeId;
  const appearance = expectOptionalString(raw.appearance, `${path}.appearance`);
  if (appearance !== undefined) {
    if (!VALID_APPEARANCES.has(appearance)) {
      throw new LayoutError("invalidJSON", `${path}.appearance is invalid: ${appearance}.`);
    }
    out.appearance = appearance as LayoutThemeAppearance;
  }
  const surfaceToken = expectOptionalString(raw.surfaceToken, `${path}.surfaceToken`);
  if (surfaceToken !== undefined) out.surfaceToken = surfaceToken;
  return out;
}

function parseShelf(raw: unknown, path: string): ShelfSemantics | undefined {
  if (raw === undefined || raw === null) return undefined;
  if (!isRecord(raw)) throw new LayoutError("invalidJSON", `${path} must be an object.`);
  return {
    expanded: expectBoolean(raw.expanded, `${path}.expanded`),
    compactColumns: expectInteger(raw.compactColumns, `${path}.compactColumns`),
    expandedColumns: expectInteger(raw.expandedColumns, `${path}.expandedColumns`),
    retentionDays: expectInteger(raw.retentionDays, `${path}.retentionDays`),
    captureEnabled: expectBoolean(raw.captureEnabled, `${path}.captureEnabled`),
    showFooterActions: expectBoolean(raw.showFooterActions, `${path}.showFooterActions`),
  };
}

function parseOptions(raw: unknown, path: string): Record<string, LayoutOptionValue> | undefined {
  if (raw === undefined || raw === null) return undefined;
  if (!isRecord(raw)) throw new LayoutError("invalidJSON", `${path} must be an object.`);
  const out: Record<string, LayoutOptionValue> = {};
  for (const [key, val] of Object.entries(raw)) {
    if (typeof val === "string" || typeof val === "boolean" || (typeof val === "number" && Number.isFinite(val))) {
      out[key] = val;
    } else if (Array.isArray(val) && val.every((item) => typeof item === "string")) {
      out[key] = [...val];
    } else {
      throw new LayoutError("invalidJSON", `${path}.${key} has an unsupported option value.`);
    }
  }
  return out;
}

function parseWidget(raw: unknown, path: string): LayoutWidget {
  if (!isRecord(raw)) throw new LayoutError("invalidJSON", `${path} must be an object.`);
  const kind = expectString(raw.kind, `${path}.kind`);
  if (!VALID_WIDGET_KINDS.has(kind)) {
    throw new LayoutError("invalidJSON", `${path}.kind is invalid: ${kind}.`);
  }
  if (!isRecord(raw.source)) throw new LayoutError("invalidJSON", `${path}.source must be an object.`);
  const domain = expectString(raw.source.domain, `${path}.source.domain`);
  if (!VALID_DOMAINS.has(domain)) {
    throw new LayoutError("invalidJSON", `${path}.source.domain is invalid: ${domain}.`);
  }
  const source: LayoutSourceRef = {
    domain: domain as LayoutSourceDomain,
    targetId: expectString(raw.source.targetId, `${path}.source.targetId`),
  };
  const scope = expectOptionalString(raw.source.scope, `${path}.source.scope`);
  if (scope !== undefined) source.scope = scope;
  const qualifier = expectOptionalString(raw.source.qualifier, `${path}.source.qualifier`);
  if (qualifier !== undefined) source.qualifier = qualifier;

  if (!isRecord(raw.frame)) throw new LayoutError("invalidJSON", `${path}.frame must be an object.`);
  const frame: LayoutFrame = {
    x: expectInteger(raw.frame.x, `${path}.frame.x`),
    y: expectInteger(raw.frame.y, `${path}.frame.y`),
    w: expectInteger(raw.frame.w, `${path}.frame.w`),
    h: expectInteger(raw.frame.h, `${path}.frame.h`),
  };

  let constraints: LayoutSizeConstraints | undefined;
  if (raw.constraints !== undefined && raw.constraints !== null) {
    if (!isRecord(raw.constraints)) throw new LayoutError("invalidJSON", `${path}.constraints must be an object.`);
    constraints = {
      minW: expectInteger(raw.constraints.minW, `${path}.constraints.minW`),
      minH: expectInteger(raw.constraints.minH, `${path}.constraints.minH`),
    };
    if (raw.constraints.maxW !== undefined && raw.constraints.maxW !== null) {
      constraints.maxW = expectInteger(raw.constraints.maxW, `${path}.constraints.maxW`);
    }
    if (raw.constraints.maxH !== undefined && raw.constraints.maxH !== null) {
      constraints.maxH = expectInteger(raw.constraints.maxH, `${path}.constraints.maxH`);
    }
  }

  const widget: LayoutWidget = {
    id: expectString(raw.id, `${path}.id`),
    kind: kind as LayoutWidgetKind,
    source,
    frame,
    hidden: expectBoolean(raw.hidden, `${path}.hidden`),
    locked: expectBoolean(raw.locked, `${path}.locked`),
  };
  const title = expectOptionalString(raw.title, `${path}.title`);
  if (title !== undefined) widget.title = title;
  if (constraints !== undefined) widget.constraints = constraints;
  const themeRef = parseThemeRef(raw.themeRef, `${path}.themeRef`);
  if (themeRef !== undefined) widget.themeRef = themeRef;
  const options = parseOptions(raw.options, `${path}.options`);
  if (options !== undefined) widget.options = options;
  return widget;
}

function parseGroup(raw: unknown, path: string): LayoutWidgetGroup {
  if (!isRecord(raw)) throw new LayoutError("invalidJSON", `${path} must be an object.`);
  if (!Array.isArray(raw.widgetIds) || !raw.widgetIds.every((id) => typeof id === "string")) {
    throw new LayoutError("invalidJSON", `${path}.widgetIds must be a string array.`);
  }
  const group: LayoutWidgetGroup = {
    id: expectString(raw.id, `${path}.id`),
    name: expectString(raw.name, `${path}.name`),
    widgetIds: [...raw.widgetIds],
    collapsed: expectBoolean(raw.collapsed, `${path}.collapsed`),
  };
  const themeRef = parseThemeRef(raw.themeRef, `${path}.themeRef`);
  if (themeRef !== undefined) group.themeRef = themeRef;
  return group;
}

function parseScreen(raw: unknown, path: string): LayoutScreen {
  if (!isRecord(raw)) throw new LayoutError("invalidJSON", `${path} must be an object.`);
  const kind = expectString(raw.kind, `${path}.kind`);
  if (!VALID_SCREEN_KINDS.has(kind)) {
    throw new LayoutError("invalidJSON", `${path}.kind is invalid: ${kind}.`);
  }
  if (!isRecord(raw.grid)) throw new LayoutError("invalidJSON", `${path}.grid must be an object.`);
  const packing = expectString(raw.grid.packing, `${path}.grid.packing`);
  if (!VALID_PACKING.has(packing)) {
    throw new LayoutError("invalidJSON", `${path}.grid.packing is invalid: ${packing}.`);
  }
  const rowUnit = expectString(raw.grid.rowUnit, `${path}.grid.rowUnit`);
  if (!VALID_ROW_UNITS.has(rowUnit)) {
    throw new LayoutError("invalidJSON", `${path}.grid.rowUnit is invalid: ${rowUnit}.`);
  }
  if (!Array.isArray(raw.widgets)) throw new LayoutError("invalidJSON", `${path}.widgets must be an array.`);
  if (!Array.isArray(raw.groups)) throw new LayoutError("invalidJSON", `${path}.groups must be an array.`);

  const screen: LayoutScreen = {
    id: expectString(raw.id, `${path}.id`),
    name: expectString(raw.name, `${path}.name`),
    kind: kind as LayoutScreenKind,
    grid: {
      columns: expectInteger(raw.grid.columns, `${path}.grid.columns`),
      packing: packing as LayoutPackingMode,
      rowUnit: rowUnit as LayoutRowUnit,
    },
    widgets: raw.widgets.map((w, i) => parseWidget(w, `${path}.widgets[${i}]`)),
    groups: raw.groups.map((g, i) => parseGroup(g, `${path}.groups[${i}]`)),
  };

  const builtInRole = expectOptionalString(raw.builtInRole, `${path}.builtInRole`);
  if (builtInRole !== undefined) {
    if (!VALID_ROLES.has(builtInRole)) {
      throw new LayoutError("invalidJSON", `${path}.builtInRole is invalid: ${builtInRole}.`);
    }
    screen.builtInRole = builtInRole as LayoutBuiltInRole;
  }
  const icon = expectOptionalString(raw.icon, `${path}.icon`);
  if (icon !== undefined) screen.icon = icon;
  const themeRef = parseThemeRef(raw.themeRef, `${path}.themeRef`);
  if (themeRef !== undefined) screen.themeRef = themeRef;
  const shelf = parseShelf(raw.shelf, `${path}.shelf`);
  if (shelf !== undefined) screen.shelf = shelf;
  return screen;
}

function parseProfile(raw: unknown, path: string): LayoutProfile {
  if (!isRecord(raw)) throw new LayoutError("invalidJSON", `${path} must be an object.`);
  if (!Array.isArray(raw.screens)) throw new LayoutError("invalidJSON", `${path}.screens must be an array.`);
  const profile: LayoutProfile = {
    id: expectString(raw.id, `${path}.id`),
    name: expectString(raw.name, `${path}.name`),
    activeScreenId: expectString(raw.activeScreenId, `${path}.activeScreenId`),
    screens: raw.screens.map((s, i) => parseScreen(s, `${path}.screens[${i}]`)),
  };
  const themeRef = parseThemeRef(raw.themeRef, `${path}.themeRef`);
  if (themeRef !== undefined) profile.themeRef = themeRef;
  return profile;
}

export function decodeLayoutDocument(json: string): LayoutDocument {
  let raw: unknown;
  try {
    raw = JSON.parse(json);
  } catch (err) {
    throw new LayoutError("invalidJSON", err instanceof Error ? err.message : String(err));
  }
  if (!isRecord(raw)) {
    throw new LayoutError("invalidJSON", "Root JSON value must be an object.");
  }
  const schemaVersion = expectInteger(raw.schemaVersion, "schemaVersion");
  if (schemaVersion !== LAYOUT_SCHEMA_VERSION) {
    throw new LayoutError("unsupportedSchemaVersion", `Unsupported layout schema version: ${schemaVersion}.`);
  }
  if (!Array.isArray(raw.profiles)) {
    throw new LayoutError("invalidJSON", "profiles must be an array.");
  }
  return {
    schemaVersion,
    documentId: expectString(raw.documentId, "documentId"),
    activeProfileId: expectString(raw.activeProfileId, "activeProfileId"),
    profiles: raw.profiles.map((p, i) => parseProfile(p, `profiles[${i}]`)),
  };
}
