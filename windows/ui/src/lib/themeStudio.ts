// Theme Studio document model, immutable scoped editing helpers, client-side PR #48
// look compiler (for zero-latency live preview & browser demo parity), and undo/redo history.

import {
  DEFAULT_BORDERS,
  DEFAULT_EFFECTS,
  DEFAULT_LOOK,
  DEFAULT_METERS,
  DEFAULT_MOTION,
  DEFAULT_SPACING,
  DEFAULT_TYPOGRAPHY,
  normalizeLook,
  type NormalizedThemeLook,
} from "./theme.svelte";
import {
  FILL_INK_PAIRS,
  PAINT_TOKEN_KEYS,
  builtinTokenHex,
  formatHex,
  parseHex,
  readableInk,
  rgb24ToRgba,
} from "./themeColor";
import type {
  ThemeBackground,
  ThemeBackgroundSlot,
  ThemeBorderStyleKind,
  ThemeChartStyleKind,
  ThemeDensity,
  ThemeDisplayFontWeight,
  ThemeFontWeight,
  ThemeLook,
  ThemeMaterial,
  ThemeMeterStyleKind,
  ThemeMotionPreset,
  ThemeOverrideLook,
  ThemeOverrides,
  ThemePatternKind,
  ThemeShadowLevel,
  ThemeSwatch,
} from "./types";

export const BACKGROUND_SLOTS: readonly ThemeBackgroundSlot[] = [
  "accent",
  "coral",
  "mono",
  "lavender",
  "sky",
  "neutral",
  "surface",
];

const SLOT_DEFAULT_INK: Record<ThemeBackgroundSlot, string> = {
  accent: "accent-ink",
  coral: "coral-ink",
  mono: "mono-ink",
  lavender: "lavender-ink",
  sky: "sky-ink",
  neutral: "text",
  surface: "text",
};

const PAINT_TOKEN_SET = new Set<string>(PAINT_TOKEN_KEYS);

export interface DraftGradient {
  colors: string[];
  angle?: number;
}

export interface DraftImage {
  file: string;
  opacity?: number;
}

export interface DraftPattern {
  type: ThemePatternKind;
  color?: string;
  highlight?: string;
  opacity?: number;
  spacing?: number;
  size?: number;
  fade?: "top" | "bottom";
}

export interface DraftBackground {
  gradient?: DraftGradient;
  image?: DraftImage;
  pattern?: DraftPattern;
}

export interface ThemeLayerDoc {
  reset?: string | string[];
  colors?: Record<string, string>;
  light?: Record<string, string>;
  dark?: Record<string, string>;
  shape?: { radius?: number; gap?: number; pill?: number };
  fonts?: { text?: string | string[]; display?: string | string[] };
  backgrounds?: Record<string, DraftBackground>;
  typography?: {
    scale?: number;
    "display-scale"?: number;
    weight?: ThemeFontWeight;
    "display-weight"?: ThemeDisplayFontWeight;
    "tabular-numbers"?: boolean;
  };
  spacing?: {
    density?: ThemeDensity;
    padding?: number;
    "item-gap"?: number;
  };
  borders?: {
    width?: number;
    style?: ThemeBorderStyleKind;
    color?: string;
    opacity?: number;
  };
  effects?: {
    shadow?: ThemeShadowLevel;
    "shadow-radius"?: number;
    "shadow-y"?: number;
    "shadow-opacity"?: number;
    material?: ThemeMaterial;
    blur?: number;
    opacity?: number;
  };
  motion?: {
    preset?: ThemeMotionPreset;
    "duration-scale"?: number;
    "animated-patterns"?: boolean;
    "respect-reduce-motion"?: boolean;
  };
  meters?: {
    style?: ThemeMeterStyleKind;
    "chart-style"?: ThemeChartStyleKind;
    thickness?: number;
    radius?: number;
    "track-opacity"?: number;
    "show-labels"?: boolean;
    fill?: string;
    track?: string;
  };
}

export interface ThemeDocument extends ThemeLayerDoc {
  name?: string;
  overrides?: {
    screens?: Record<string, ThemeLayerDoc>;
    "widget-types"?: Record<string, ThemeLayerDoc>;
    "widget-instances"?: Record<string, ThemeLayerDoc>;
  };
}

export type StudioScope =
  | { kind: "global" }
  | { kind: "screen"; id: string }
  | { kind: "widget-type"; id: string }
  | { kind: "widget-instance"; id: string };

export type AppearanceTarget = "colors" | "light" | "dark";

export interface ImagePreviewEntry {
  path: string;
  version: number;
}

export function cloneDoc<T>(value: T): T {
  return JSON.parse(JSON.stringify(value));
}

export function slugifyId(raw: string): string {
  let out = "";
  let prevDash = false;
  for (const ch of raw.trim().toLowerCase()) {
    if ((ch >= "a" && ch <= "z") || (ch >= "0" && ch <= "9") || ch === "_") {
      out += ch;
      prevDash = false;
    } else if (!prevDash && out.length > 0) {
      out += "-";
      prevDash = true;
    }
  }
  const trimmed = out.replace(/^[-_.]+|[-_.]+$/g, "");
  return trimmed.length > 0 ? trimmed.slice(0, 64) : "custom-theme";
}

function clamp(v: number, min: number, max: number): number {
  if (!Number.isFinite(v)) return min;
  return Math.max(min, Math.min(max, v));
}

function isPlainObject(v: unknown): v is Record<string, unknown> {
  return typeof v === "object" && v !== null && !Array.isArray(v);
}

/** Converts a CSS paint string (`var(--accent)` or `#RRGGBB`) back to theme JSON paint (`accent` or `#RRGGBB`). */
export function cssPaintToJson(paint: string | undefined): string | undefined {
  if (!paint) return undefined;
  const m = /^var\(--([a-z0-9-]+)\)$/i.exec(paint.trim());
  return m ? m[1] : paint.trim();
}

/** Converts a theme JSON paint (`accent` or `#RRGGBB`) into CSS (`var(--accent)` or `#RRGGBB`). */
export function jsonPaintToCss(raw: string | undefined): string | undefined {
  if (!raw) return undefined;
  const trimmed = raw.trim();
  const parsed = parseHex(trimmed);
  if (parsed) return formatHex(parsed);
  if (PAINT_TOKEN_SET.has(trimmed)) return `var(--${trimmed})`;
  return undefined;
}

export function firstFontFamily(value: string | string[] | undefined): string | null {
  if (typeof value === "string") {
    const t = value.trim();
    return t || null;
  }
  if (Array.isArray(value)) {
    for (const item of value) {
      if (typeof item === "string" && item.trim()) return item.trim();
    }
  }
  return null;
}

export function normalizeResetList(reset: string | string[] | undefined): string[] {
  if (!reset) return [];
  const raw = Array.isArray(reset) ? reset : [reset];
  return [...new Set(raw.map((s) => s.trim()).filter(Boolean))].sort();
}

/** Reads the editable layer object for `scope` (empty object when not yet overridden). */
export function getScopeLayer(doc: ThemeDocument, scope: StudioScope): ThemeLayerDoc {
  if (scope.kind === "global") return doc;
  const group =
    scope.kind === "screen"
      ? doc.overrides?.screens
      : scope.kind === "widget-type"
        ? doc.overrides?.["widget-types"]
        : doc.overrides?.["widget-instances"];
  return group?.[scope.id] ?? {};
}

/** Removes empty sub-objects so saved JSON only stores intentional overrides. */
function pruneLayer(layer: ThemeLayerDoc): ThemeLayerDoc {
  const clean: ThemeLayerDoc = { ...layer };
  const recordKeys: Array<keyof ThemeLayerDoc> = [
    "colors",
    "light",
    "dark",
    "shape",
    "fonts",
    "typography",
    "spacing",
    "borders",
    "effects",
    "motion",
    "meters",
  ];
  for (const key of recordKeys) {
    const val = clean[key];
    if (isPlainObject(val)) {
      const pruned: Record<string, unknown> = {};
      for (const [k, v] of Object.entries(val)) {
        if (v !== undefined && v !== null && v !== "") pruned[k] = v;
      }
      if (Object.keys(pruned).length === 0) delete clean[key];
      else (clean as Record<string, unknown>)[key] = pruned;
    } else if (val === undefined) {
      delete clean[key];
    }
  }
  if (clean.backgrounds) {
    const bgs: Record<string, DraftBackground> = {};
    for (const [slot, bg] of Object.entries(clean.backgrounds)) {
      const entry: DraftBackground = {};
      if (bg.gradient && bg.gradient.colors.length >= 2) entry.gradient = bg.gradient;
      if (bg.image && bg.image.file.trim()) entry.image = bg.image;
      if (bg.pattern) entry.pattern = bg.pattern;
      if (entry.gradient || entry.image || entry.pattern) bgs[slot] = entry;
    }
    if (Object.keys(bgs).length === 0) delete clean.backgrounds;
    else clean.backgrounds = bgs;
  }
  const resets = normalizeResetList(clean.reset);
  if (resets.length === 0) delete clean.reset;
  else clean.reset = resets;
  return clean;
}

function isLayerEmpty(layer: ThemeLayerDoc): boolean {
  const keys = Object.keys(layer).filter((k) => k !== "name" && k !== "overrides");
  return keys.length === 0;
}

/** Immutably updates a scope layer inside `doc` and cleans up empty sections/scopes. */
export function updateScopeLayer(
  doc: ThemeDocument,
  scope: StudioScope,
  mutate: (layer: ThemeLayerDoc) => void,
): ThemeDocument {
  const next = cloneDoc(doc);
  if (scope.kind === "global") {
    mutate(next);
    const { name, overrides, ...rest } = next;
    const pruned = pruneLayer(rest);
    const result: ThemeDocument = {};
    if (name && name.trim()) result.name = name;
    Object.assign(result, pruned);
    if (overrides) {
      const ov: NonNullable<ThemeDocument["overrides"]> = {};
      if (overrides.screens && Object.keys(overrides.screens).length > 0) ov.screens = overrides.screens;
      if (overrides["widget-types"] && Object.keys(overrides["widget-types"]).length > 0) {
        ov["widget-types"] = overrides["widget-types"];
      }
      if (overrides["widget-instances"] && Object.keys(overrides["widget-instances"]).length > 0) {
        ov["widget-instances"] = overrides["widget-instances"];
      }
      if (Object.keys(ov).length > 0) result.overrides = ov;
    }
    return result;
  }

  const bucketKey =
    scope.kind === "screen" ? "screens" : scope.kind === "widget-type" ? "widget-types" : "widget-instances";
  if (!next.overrides) next.overrides = {};
  if (!next.overrides[bucketKey]) next.overrides[bucketKey] = {};
  const bucket = next.overrides[bucketKey]!;
  const layer = cloneDoc(bucket[scope.id] ?? {});
  mutate(layer);
  const pruned = pruneLayer(layer);
  if (isLayerEmpty(pruned)) {
    delete bucket[scope.id];
  } else {
    bucket[scope.id] = pruned;
  }
  if (Object.keys(bucket).length === 0) delete next.overrides[bucketKey];
  if (
    !next.overrides.screens &&
    !next.overrides["widget-types"] &&
    !next.overrides["widget-instances"]
  ) {
    delete next.overrides;
  }
  return next;
}

export function setScopeResetTarget(
  doc: ThemeDocument,
  scope: StudioScope,
  target: string,
  enabled: boolean,
): ThemeDocument {
  if (scope.kind === "global") return doc;
  return updateScopeLayer(doc, scope, (layer) => {
    const set = new Set(normalizeResetList(layer.reset));
    if (enabled) set.add(target);
    else set.delete(target);
    layer.reset = [...set].sort();
  });
}

export function clearScopeOverrides(doc: ThemeDocument, scope: StudioScope): ThemeDocument {
  if (scope.kind === "global") {
    return doc.name ? { name: doc.name, ...(doc.overrides ? { overrides: cloneDoc(doc.overrides) } : {}) } : {};
  }
  return updateScopeLayer(doc, scope, (layer) => {
    for (const k of Object.keys(layer)) delete (layer as Record<string, unknown>)[k];
  });
}

export function clearSection(
  doc: ThemeDocument,
  scope: StudioScope,
  section: keyof ThemeLayerDoc,
): ThemeDocument {
  return updateScopeLayer(doc, scope, (layer) => {
    delete layer[section];
  });
}

/** Counts how many sections/resets are actively set on `scope`. */
export function countScopeEntries(doc: ThemeDocument, scope: StudioScope): number {
  const layer = getScopeLayer(doc, scope);
  let count = 0;
  for (const [k, v] of Object.entries(layer)) {
    if (k === "name" || k === "overrides" || v == null) continue;
    if (k === "reset") count += normalizeResetList(layer.reset).length;
    else if (isPlainObject(v)) count += Object.keys(v).length;
    else count += 1;
  }
  return count;
}

/** Lists known scope ids of a given kind already defined in `doc`, merged with built-in panel defaults. */
export function listScopeIds(doc: ThemeDocument, kind: "screen" | "widget-type" | "widget-instance"): string[] {
  const defaults =
    kind === "screen"
      ? ["usage", "shelf"]
      : kind === "widget-type"
        ? ["provider-card", "spend"]
        : ["claude", "codex", "cursor", "antigravity", "spend"];
  const map =
    kind === "screen"
      ? doc.overrides?.screens
      : kind === "widget-type"
        ? doc.overrides?.["widget-types"]
        : doc.overrides?.["widget-instances"];
  const set = new Set(defaults);
  if (map) {
    for (const id of Object.keys(map)) set.add(id);
  }
  return [...set];
}

function compileBackgrounds(
  bgs: Record<string, DraftBackground> | undefined,
  imagePreviews?: Record<string, ImagePreviewEntry>,
  baseBackgrounds?: Record<string, ThemeBackground>,
): Record<string, ThemeBackground> {
  const out: Record<string, ThemeBackground> = {};
  if (!bgs) return out;
  for (const slot of BACKGROUND_SLOTS) {
    const src = bgs[slot];
    if (!src) continue;
    const built: ThemeBackground = {};
    if (src.gradient && src.gradient.colors.length >= 2) {
      const colors = src.gradient.colors.map(jsonPaintToCss).filter((c): c is string => Boolean(c));
      if (colors.length >= 2) {
        built.gradient = {
          colors,
          angle: clamp(src.gradient.angle ?? 180, -360, 360),
        };
      }
    }
    if (src.image && src.image.file.trim()) {
      const file = src.image.file.trim();
      const preview = imagePreviews?.[file];
      const existing = baseBackgrounds?.[slot]?.image;
      const path = preview?.path ?? (existing?.path.endsWith(file) ? existing.path : null);
      if (path) {
        built.image = {
          path,
          opacity: clamp(src.image.opacity ?? 1, 0, 1),
          version: preview?.version ?? existing?.version ?? 1,
        };
      }
    }
    if (src.pattern) {
      const p = src.pattern;
      const color = jsonPaintToCss(p.color) ?? `var(--${SLOT_DEFAULT_INK[slot]})`;
      const highlight = jsonPaintToCss(p.highlight);
      built.pattern = {
        type: p.type,
        color,
        ...(highlight ? { highlight } : {}),
        opacity: clamp(p.opacity ?? 0.25, 0, 1),
        spacing: clamp(p.spacing ?? 8, 3, 64),
        size: clamp(p.size ?? 1.5, 0.5, 16),
        fade: p.fade === "top" || p.fade === "bottom" ? p.fade : null,
      };
    }
    if (built.gradient || built.image || built.pattern) out[slot] = built;
  }
  return out;
}

function compileColorMaps(layer: ThemeLayerDoc): { light: Record<string, string>; dark: Record<string, string> } {
  const light: Record<string, string> = {};
  const dark: Record<string, string> = {};
  const apply = (src: Record<string, string> | undefined, target: Record<string, string>) => {
    if (!src) return;
    for (const [k, raw] of Object.entries(src)) {
      const parsed = parseHex(raw);
      if (parsed) target[k] = formatHex(parsed);
    }
  };
  apply(layer.colors, light);
  apply(layer.colors, dark);
  apply(layer.light, light);
  apply(layer.dark, dark);

  // Auto-derive ink when a fill is set without its explicit `-ink` in this layer (matches Rust).
  for (const map of [light, dark]) {
    for (const [fill, ink] of FILL_INK_PAIRS) {
      if (map[fill] && !map[ink]) {
        map[ink] = readableInk(map[fill]);
      }
    }
  }
  return { light, dark };
}

function compileOverrideLayer(
  layer: ThemeLayerDoc,
  imagePreviews?: Record<string, ImagePreviewEntry>,
  baseBackgrounds?: Record<string, ThemeBackground>,
): ThemeOverrideLook {
  const { light, dark } = compileColorMaps(layer);
  const out: ThemeOverrideLook = {};
  const resets = normalizeResetList(layer.reset);
  if (resets.length > 0) out.resets = resets;
  if (Object.keys(light).length > 0) out.light = light;
  if (Object.keys(dark).length > 0) out.dark = dark;
  if (layer.shape?.radius != null) out.radius = clamp(layer.shape.radius, 0, 24);
  if (layer.shape?.gap != null) out.gap = clamp(layer.shape.gap, 2, 12);
  if (layer.shape?.pill != null) out.pill = clamp(layer.shape.pill, 0, 999);
  const textFont = firstFontFamily(layer.fonts?.text);
  const displayFont = firstFontFamily(layer.fonts?.display);
  if (textFont) out.textFont = textFont;
  if (displayFont) out.displayFont = displayFont;
  const bgs = compileBackgrounds(layer.backgrounds, imagePreviews, baseBackgrounds);
  if (Object.keys(bgs).length > 0) out.backgrounds = bgs;

  if (layer.typography) {
    const t: NonNullable<ThemeOverrideLook["typography"]> = {};
    if (layer.typography.scale != null) t.scale = clamp(layer.typography.scale, 0.75, 1.5);
    if (layer.typography["display-scale"] != null) t.displayScale = clamp(layer.typography["display-scale"], 0.75, 1.6);
    if (layer.typography.weight) t.weight = layer.typography.weight;
    if (layer.typography["display-weight"]) t.displayWeight = layer.typography["display-weight"];
    if (layer.typography["tabular-numbers"] != null) t.tabularNumbers = layer.typography["tabular-numbers"];
    if (Object.keys(t).length > 0) out.typography = t;
  }
  if (layer.spacing) {
    const s: NonNullable<ThemeOverrideLook["spacing"]> = {};
    if (layer.spacing.density) s.density = layer.spacing.density;
    if (layer.spacing.padding != null) s.padding = clamp(layer.spacing.padding, 4, 28);
    if (layer.spacing["item-gap"] != null) s.itemGap = clamp(layer.spacing["item-gap"], 2, 20);
    if (Object.keys(s).length > 0) out.spacing = s;
  }
  if (layer.borders) {
    const b: NonNullable<ThemeOverrideLook["borders"]> = {};
    if (layer.borders.width != null) b.width = clamp(layer.borders.width, 0, 4);
    if (layer.borders.style) b.style = layer.borders.style;
    const color = jsonPaintToCss(layer.borders.color);
    if (color) b.color = color;
    if (layer.borders.opacity != null) b.opacity = clamp(layer.borders.opacity, 0, 1);
    if (Object.keys(b).length > 0) out.borders = b;
  }
  if (layer.effects) {
    const e: NonNullable<ThemeOverrideLook["effects"]> = {};
    if (layer.effects.shadow) e.shadow = layer.effects.shadow;
    if (layer.effects["shadow-radius"] != null) e.shadowRadius = clamp(layer.effects["shadow-radius"], 0, 48);
    if (layer.effects["shadow-y"] != null) e.shadowY = clamp(layer.effects["shadow-y"], -16, 24);
    if (layer.effects["shadow-opacity"] != null) e.shadowOpacity = clamp(layer.effects["shadow-opacity"], 0, 1);
    if (layer.effects.material) e.material = layer.effects.material;
    if (layer.effects.blur != null) e.blur = clamp(layer.effects.blur, 0, 40);
    if (layer.effects.opacity != null) e.opacity = clamp(layer.effects.opacity, 0.2, 1);
    if (Object.keys(e).length > 0) out.effects = e;
  }
  if (layer.motion) {
    const m: NonNullable<ThemeOverrideLook["motion"]> = {};
    if (layer.motion.preset) m.preset = layer.motion.preset;
    if (layer.motion["duration-scale"] != null) m.durationScale = clamp(layer.motion["duration-scale"], 0, 2);
    if (layer.motion["animated-patterns"] != null) m.animatedPatterns = layer.motion["animated-patterns"];
    if (layer.motion["respect-reduce-motion"] != null) m.respectReduceMotion = layer.motion["respect-reduce-motion"];
    if (Object.keys(m).length > 0) out.motion = m;
  }
  if (layer.meters) {
    const m: NonNullable<ThemeOverrideLook["meters"]> = {};
    if (layer.meters.style) m.style = layer.meters.style;
    if (layer.meters["chart-style"]) m.chartStyle = layer.meters["chart-style"];
    if (layer.meters.thickness != null) m.thickness = clamp(layer.meters.thickness, 2, 20);
    if (layer.meters.radius != null) m.radius = clamp(layer.meters.radius, 0, 999);
    if (layer.meters["track-opacity"] != null) m.trackOpacity = clamp(layer.meters["track-opacity"], 0, 1);
    if (layer.meters["show-labels"] != null) m.showLabels = layer.meters["show-labels"];
    const fill = jsonPaintToCss(layer.meters.fill);
    if (fill) m.fill = fill;
    const track = jsonPaintToCss(layer.meters.track);
    if (track) m.track = track;
    if (Object.keys(m).length > 0) out.meters = m;
  }
  return out;
}

/** Compiles an editable ThemeDocument into a NormalizedThemeLook for zero-latency live preview. */
export function compileDraftToLook(
  doc: ThemeDocument,
  imagePreviews?: Record<string, ImagePreviewEntry>,
  baseBackgrounds?: Record<string, ThemeBackground>,
): NormalizedThemeLook {
  const { light, dark } = compileColorMaps(doc);
  const textFont = firstFontFamily(doc.fonts?.text);
  const displayFont = firstFontFamily(doc.fonts?.display) ?? textFont;

  const overrides: ThemeOverrides = {};
  if (doc.overrides?.screens) {
    overrides.screens = {};
    for (const [id, layer] of Object.entries(doc.overrides.screens)) {
      overrides.screens[id] = compileOverrideLayer(layer, imagePreviews, baseBackgrounds);
    }
  }
  if (doc.overrides?.["widget-types"]) {
    overrides.widgetTypes = {};
    for (const [id, layer] of Object.entries(doc.overrides["widget-types"])) {
      overrides.widgetTypes[id] = compileOverrideLayer(layer, imagePreviews, baseBackgrounds);
    }
  }
  if (doc.overrides?.["widget-instances"]) {
    overrides.widgetInstances = {};
    for (const [id, layer] of Object.entries(doc.overrides["widget-instances"])) {
      overrides.widgetInstances[id] = compileOverrideLayer(layer, imagePreviews, baseBackgrounds);
    }
  }

  return normalizeLook({
    light,
    dark,
    radius: clamp(doc.shape?.radius ?? DEFAULT_LOOK.radius, 0, 24),
    gap: clamp(doc.shape?.gap ?? DEFAULT_LOOK.gap, 2, 12),
    pill: clamp(doc.shape?.pill ?? DEFAULT_LOOK.pill, 0, 999),
    textFont,
    displayFont,
    backgrounds: compileBackgrounds(doc.backgrounds, imagePreviews, baseBackgrounds),
    typography: {
      scale: clamp(doc.typography?.scale ?? DEFAULT_TYPOGRAPHY.scale, 0.75, 1.5),
      displayScale: clamp(doc.typography?.["display-scale"] ?? DEFAULT_TYPOGRAPHY.displayScale, 0.75, 1.6),
      weight: doc.typography?.weight ?? DEFAULT_TYPOGRAPHY.weight,
      displayWeight: doc.typography?.["display-weight"] ?? DEFAULT_TYPOGRAPHY.displayWeight,
      tabularNumbers: doc.typography?.["tabular-numbers"] ?? DEFAULT_TYPOGRAPHY.tabularNumbers,
    },
    spacing: {
      density: doc.spacing?.density ?? DEFAULT_SPACING.density,
      padding: clamp(doc.spacing?.padding ?? DEFAULT_SPACING.padding, 4, 28),
      itemGap: clamp(doc.spacing?.["item-gap"] ?? DEFAULT_SPACING.itemGap, 2, 20),
    },
    borders: {
      width: clamp(doc.borders?.width ?? DEFAULT_BORDERS.width, 0, 4),
      style: doc.borders?.style ?? DEFAULT_BORDERS.style,
      color: jsonPaintToCss(doc.borders?.color) ?? DEFAULT_BORDERS.color,
      opacity: clamp(doc.borders?.opacity ?? DEFAULT_BORDERS.opacity, 0, 1),
    },
    effects: {
      shadow: doc.effects?.shadow ?? DEFAULT_EFFECTS.shadow,
      shadowRadius: clamp(doc.effects?.["shadow-radius"] ?? DEFAULT_EFFECTS.shadowRadius, 0, 48),
      shadowY: clamp(doc.effects?.["shadow-y"] ?? DEFAULT_EFFECTS.shadowY, -16, 24),
      shadowOpacity: clamp(doc.effects?.["shadow-opacity"] ?? DEFAULT_EFFECTS.shadowOpacity, 0, 1),
      material: doc.effects?.material ?? DEFAULT_EFFECTS.material,
      blur: clamp(doc.effects?.blur ?? DEFAULT_EFFECTS.blur, 0, 40),
      opacity: clamp(doc.effects?.opacity ?? DEFAULT_EFFECTS.opacity, 0.2, 1),
    },
    motion: {
      preset: doc.motion?.preset ?? DEFAULT_MOTION.preset,
      durationScale: clamp(doc.motion?.["duration-scale"] ?? DEFAULT_MOTION.durationScale, 0, 2),
      animatedPatterns: doc.motion?.["animated-patterns"] ?? DEFAULT_MOTION.animatedPatterns,
      respectReduceMotion: doc.motion?.["respect-reduce-motion"] ?? DEFAULT_MOTION.respectReduceMotion,
    },
    meters: {
      style: doc.meters?.style ?? DEFAULT_METERS.style,
      chartStyle: doc.meters?.["chart-style"] ?? DEFAULT_METERS.chartStyle,
      thickness: clamp(doc.meters?.thickness ?? DEFAULT_METERS.thickness, 2, 20),
      radius: clamp(doc.meters?.radius ?? DEFAULT_METERS.radius, 0, 999),
      trackOpacity: clamp(doc.meters?.["track-opacity"] ?? DEFAULT_METERS.trackOpacity, 0, 1),
      showLabels: doc.meters?.["show-labels"] ?? DEFAULT_METERS.showLabels,
      fill: jsonPaintToCss(doc.meters?.fill),
      track: jsonPaintToCss(doc.meters?.track),
    },
    overrides,
  });
}

/** Converts an existing ThemeLook into a clean ThemeDocument (used as fallback in browser demo mode). */
export function lookToDraftDocument(raw: ThemeLook, title: string): ThemeDocument {
  const look = normalizeLook(raw);
  const doc: ThemeDocument = { name: title };
  const shared: Record<string, string> = {};
  const lightOnly: Record<string, string> = {};
  const darkOnly: Record<string, string> = {};
  const allKeys = new Set([...Object.keys(look.light), ...Object.keys(look.dark)]);
  for (const k of allKeys) {
    const l = look.light[k];
    const d = look.dark[k];
    if (l && d && l.toUpperCase() === d.toUpperCase()) shared[k] = l;
    else {
      if (l) lightOnly[k] = l;
      if (d) darkOnly[k] = d;
    }
  }
  if (Object.keys(shared).length > 0) doc.colors = shared;
  if (Object.keys(lightOnly).length > 0) doc.light = lightOnly;
  if (Object.keys(darkOnly).length > 0) doc.dark = darkOnly;

  const shape: NonNullable<ThemeDocument["shape"]> = {};
  if (look.radius !== DEFAULT_LOOK.radius) shape.radius = look.radius;
  if (look.gap !== DEFAULT_LOOK.gap) shape.gap = look.gap;
  if (look.pill !== DEFAULT_LOOK.pill) shape.pill = look.pill;
  if (Object.keys(shape).length > 0) doc.shape = shape;

  const fonts: NonNullable<ThemeDocument["fonts"]> = {};
  if (look.textFont) fonts.text = look.textFont;
  if (look.displayFont && look.displayFont !== look.textFont) fonts.display = look.displayFont;
  if (Object.keys(fonts).length > 0) doc.fonts = fonts;

  if (Object.keys(look.backgrounds).length > 0) {
    doc.backgrounds = {};
    for (const [slot, bg] of Object.entries(look.backgrounds)) {
      const entry: DraftBackground = {};
      if (bg.gradient) {
        entry.gradient = {
          colors: bg.gradient.colors.map((c) => cssPaintToJson(c) ?? c),
          angle: bg.gradient.angle,
        };
      }
      if (bg.image) {
        const file = bg.image.path.split(/[\\/]/).pop() ?? bg.image.path;
        entry.image = { file, opacity: bg.image.opacity };
      }
      if (bg.pattern) {
        entry.pattern = {
          type: bg.pattern.type,
          color: cssPaintToJson(bg.pattern.color),
          ...(bg.pattern.highlight ? { highlight: cssPaintToJson(bg.pattern.highlight) } : {}),
          opacity: bg.pattern.opacity,
          spacing: bg.pattern.spacing,
          size: bg.pattern.size,
          ...(bg.pattern.fade ? { fade: bg.pattern.fade } : {}),
        };
      }
      doc.backgrounds[slot] = entry;
    }
  }

  const typo: NonNullable<ThemeDocument["typography"]> = {};
  if (look.typography.scale !== DEFAULT_TYPOGRAPHY.scale) typo.scale = look.typography.scale;
  if (look.typography.displayScale !== DEFAULT_TYPOGRAPHY.displayScale) typo["display-scale"] = look.typography.displayScale;
  if (look.typography.weight !== DEFAULT_TYPOGRAPHY.weight) typo.weight = look.typography.weight;
  if (look.typography.displayWeight !== DEFAULT_TYPOGRAPHY.displayWeight) typo["display-weight"] = look.typography.displayWeight;
  if (look.typography.tabularNumbers !== DEFAULT_TYPOGRAPHY.tabularNumbers) typo["tabular-numbers"] = look.typography.tabularNumbers;
  if (Object.keys(typo).length > 0) doc.typography = typo;

  const spacing: NonNullable<ThemeDocument["spacing"]> = {};
  if (look.spacing.density !== DEFAULT_SPACING.density) spacing.density = look.spacing.density;
  if (look.spacing.padding !== DEFAULT_SPACING.padding) spacing.padding = look.spacing.padding;
  if (look.spacing.itemGap !== DEFAULT_SPACING.itemGap) spacing["item-gap"] = look.spacing.itemGap;
  if (Object.keys(spacing).length > 0) doc.spacing = spacing;

  const borders: NonNullable<ThemeDocument["borders"]> = {};
  if (look.borders.width !== DEFAULT_BORDERS.width) borders.width = look.borders.width;
  if (look.borders.style !== DEFAULT_BORDERS.style) borders.style = look.borders.style;
  if (look.borders.color !== DEFAULT_BORDERS.color) borders.color = cssPaintToJson(look.borders.color);
  if (look.borders.opacity !== DEFAULT_BORDERS.opacity) borders.opacity = look.borders.opacity;
  if (Object.keys(borders).length > 0) doc.borders = borders;

  const effects: NonNullable<ThemeDocument["effects"]> = {};
  if (look.effects.shadow !== DEFAULT_EFFECTS.shadow) effects.shadow = look.effects.shadow;
  if (look.effects.shadowRadius !== DEFAULT_EFFECTS.shadowRadius) effects["shadow-radius"] = look.effects.shadowRadius;
  if (look.effects.shadowY !== DEFAULT_EFFECTS.shadowY) effects["shadow-y"] = look.effects.shadowY;
  if (look.effects.shadowOpacity !== DEFAULT_EFFECTS.shadowOpacity) effects["shadow-opacity"] = look.effects.shadowOpacity;
  if (look.effects.material !== DEFAULT_EFFECTS.material) effects.material = look.effects.material;
  if (look.effects.blur !== DEFAULT_EFFECTS.blur) effects.blur = look.effects.blur;
  if (look.effects.opacity !== DEFAULT_EFFECTS.opacity) effects.opacity = look.effects.opacity;
  if (Object.keys(effects).length > 0) doc.effects = effects;

  const motion: NonNullable<ThemeDocument["motion"]> = {};
  if (look.motion.preset !== DEFAULT_MOTION.preset) motion.preset = look.motion.preset;
  if (look.motion.durationScale !== DEFAULT_MOTION.durationScale) motion["duration-scale"] = look.motion.durationScale;
  if (look.motion.animatedPatterns !== DEFAULT_MOTION.animatedPatterns) motion["animated-patterns"] = look.motion.animatedPatterns;
  if (look.motion.respectReduceMotion !== DEFAULT_MOTION.respectReduceMotion) {
    motion["respect-reduce-motion"] = look.motion.respectReduceMotion;
  }
  if (Object.keys(motion).length > 0) doc.motion = motion;

  const meters: NonNullable<ThemeDocument["meters"]> = {};
  if (look.meters.style !== DEFAULT_METERS.style) meters.style = look.meters.style;
  if (look.meters.chartStyle !== DEFAULT_METERS.chartStyle) meters["chart-style"] = look.meters.chartStyle;
  if (look.meters.thickness !== DEFAULT_METERS.thickness) meters.thickness = look.meters.thickness;
  if (look.meters.radius !== DEFAULT_METERS.radius) meters.radius = look.meters.radius;
  if (look.meters.trackOpacity !== DEFAULT_METERS.trackOpacity) meters["track-opacity"] = look.meters.trackOpacity;
  if (look.meters.showLabels !== DEFAULT_METERS.showLabels) meters["show-labels"] = look.meters.showLabels;
  if (look.meters.fill) meters.fill = cssPaintToJson(look.meters.fill);
  if (look.meters.track) meters.track = cssPaintToJson(look.meters.track);
  if (Object.keys(meters).length > 0) doc.meters = meters;

  if (look.overrides) {
    const convertOverride = (ov: ThemeOverrideLook): ThemeLayerDoc => {
      const layer: ThemeLayerDoc = {};
      if (ov.resets && ov.resets.length > 0) layer.reset = [...ov.resets];
      if (ov.light && Object.keys(ov.light).length > 0) layer.light = { ...ov.light };
      if (ov.dark && Object.keys(ov.dark).length > 0) layer.dark = { ...ov.dark };
      const sh: NonNullable<ThemeLayerDoc["shape"]> = {};
      if (ov.radius != null) sh.radius = ov.radius;
      if (ov.gap != null) sh.gap = ov.gap;
      if (ov.pill != null) sh.pill = ov.pill;
      if (Object.keys(sh).length > 0) layer.shape = sh;
      const fn: NonNullable<ThemeLayerDoc["fonts"]> = {};
      if (ov.textFont) fn.text = ov.textFont;
      if (ov.displayFont) fn.display = ov.displayFont;
      if (Object.keys(fn).length > 0) layer.fonts = fn;
      if (ov.typography) {
        layer.typography = {
          ...(ov.typography.scale != null ? { scale: ov.typography.scale } : {}),
          ...(ov.typography.displayScale != null ? { "display-scale": ov.typography.displayScale } : {}),
          ...(ov.typography.weight ? { weight: ov.typography.weight } : {}),
          ...(ov.typography.displayWeight ? { "display-weight": ov.typography.displayWeight } : {}),
          ...(ov.typography.tabularNumbers != null ? { "tabular-numbers": ov.typography.tabularNumbers } : {}),
        };
      }
      if (ov.spacing) {
        layer.spacing = {
          ...(ov.spacing.density ? { density: ov.spacing.density } : {}),
          ...(ov.spacing.padding != null ? { padding: ov.spacing.padding } : {}),
          ...(ov.spacing.itemGap != null ? { "item-gap": ov.spacing.itemGap } : {}),
        };
      }
      if (ov.borders) {
        layer.borders = {
          ...(ov.borders.width != null ? { width: ov.borders.width } : {}),
          ...(ov.borders.style ? { style: ov.borders.style } : {}),
          ...(ov.borders.color ? { color: cssPaintToJson(ov.borders.color) } : {}),
          ...(ov.borders.opacity != null ? { opacity: ov.borders.opacity } : {}),
        };
      }
      if (ov.effects) {
        layer.effects = {
          ...(ov.effects.shadow ? { shadow: ov.effects.shadow } : {}),
          ...(ov.effects.shadowRadius != null ? { "shadow-radius": ov.effects.shadowRadius } : {}),
          ...(ov.effects.shadowY != null ? { "shadow-y": ov.effects.shadowY } : {}),
          ...(ov.effects.shadowOpacity != null ? { "shadow-opacity": ov.effects.shadowOpacity } : {}),
          ...(ov.effects.material ? { material: ov.effects.material } : {}),
          ...(ov.effects.blur != null ? { blur: ov.effects.blur } : {}),
          ...(ov.effects.opacity != null ? { opacity: ov.effects.opacity } : {}),
        };
      }
      if (ov.motion) {
        layer.motion = {
          ...(ov.motion.preset ? { preset: ov.motion.preset } : {}),
          ...(ov.motion.durationScale != null ? { "duration-scale": ov.motion.durationScale } : {}),
          ...(ov.motion.animatedPatterns != null ? { "animated-patterns": ov.motion.animatedPatterns } : {}),
          ...(ov.motion.respectReduceMotion != null ? { "respect-reduce-motion": ov.motion.respectReduceMotion } : {}),
        };
      }
      if (ov.meters) {
        layer.meters = {
          ...(ov.meters.style ? { style: ov.meters.style } : {}),
          ...(ov.meters.chartStyle ? { "chart-style": ov.meters.chartStyle } : {}),
          ...(ov.meters.thickness != null ? { thickness: ov.meters.thickness } : {}),
          ...(ov.meters.radius != null ? { radius: ov.meters.radius } : {}),
          ...(ov.meters.trackOpacity != null ? { "track-opacity": ov.meters.trackOpacity } : {}),
          ...(ov.meters.showLabels != null ? { "show-labels": ov.meters.showLabels } : {}),
          ...(ov.meters.fill ? { fill: cssPaintToJson(ov.meters.fill) } : {}),
          ...(ov.meters.track ? { track: cssPaintToJson(ov.meters.track) } : {}),
        };
      }
      return layer;
    };
    const ovOut: NonNullable<ThemeDocument["overrides"]> = {};
    if (look.overrides.screens && Object.keys(look.overrides.screens).length > 0) {
      ovOut.screens = Object.fromEntries(Object.entries(look.overrides.screens).map(([k, v]) => [k, convertOverride(v)]));
    }
    if (look.overrides.widgetTypes && Object.keys(look.overrides.widgetTypes).length > 0) {
      ovOut["widget-types"] = Object.fromEntries(
        Object.entries(look.overrides.widgetTypes).map(([k, v]) => [k, convertOverride(v)]),
      );
    }
    if (look.overrides.widgetInstances && Object.keys(look.overrides.widgetInstances).length > 0) {
      ovOut["widget-instances"] = Object.fromEntries(
        Object.entries(look.overrides.widgetInstances).map(([k, v]) => [k, convertOverride(v)]),
      );
    }
    if (Object.keys(ovOut).length > 0) doc.overrides = ovOut;
  }

  return doc;
}

/** Computes a 3-color ThemeSwatch matching Rust `ResolvedTheme::swatch`. */
export function computeLookSwatch(look: NormalizedThemeLook): ThemeSwatch {
  const pickFor = (dark: boolean): string[] => {
    const map = dark ? look.dark : look.light;
    const tokenColor = (k: string) => map[k] ?? builtinTokenHex(k, dark);
    const resolvePaint = (p: string) => {
      const m = /^var\(--([a-z0-9-]+)\)$/i.exec(p);
      return m ? tokenColor(m[1]) : p;
    };
    const candidates: Array<string | null> = [tokenColor("coral"), tokenColor("accent")];
    for (const slot of ["coral", "accent"]) {
      const bg = look.backgrounds[slot];
      if (bg?.pattern) candidates.push(resolvePaint(bg.pattern.color));
      if (bg?.gradient) candidates.push(...bg.gradient.colors.map(resolvePaint));
    }
    for (const t of ["lavender", "sky", "mono", "text", "secondary"]) candidates.push(tokenColor(t));
    const picked: Array<{ hex: string; r: number; g: number; b: number }> = [];
    for (const raw of candidates) {
      if (!raw || picked.length >= 3) continue;
      const c = parseHex(raw);
      if (!c || c.a <= 0.5) continue;
      const distinct = picked.every((o) => Math.hypot(c.r - o.r, c.g - o.g, c.b - o.b) > 0.12);
      if (distinct) picked.push({ hex: formatHex(c), r: c.r, g: c.g, b: c.b });
    }
    if (picked.length === 0) return [formatHex(rgb24ToRgba(0x808080))];
    return picked.map((p) => p.hex);
  };
  return { light: pickFor(false), dark: pickFor(true) };
}

export function serializeThemeDocument(doc: ThemeDocument): string {
  return `${JSON.stringify(doc, null, 2)}\n`;
}

export function parseImportedThemeJson(rawText: string): { ok: true; doc: ThemeDocument } | { ok: false; error: string } {
  try {
    const parsed = JSON.parse(rawText);
    if (!isPlainObject(parsed)) {
      return { ok: false, error: "Theme file must contain a JSON object." };
    }
    return { ok: true, doc: parsed as ThemeDocument };
  } catch (e) {
    return { ok: false, error: e instanceof Error ? e.message : "Invalid JSON." };
  }
}

export interface DraftHistory {
  past: ThemeDocument[];
  present: ThemeDocument;
  future: ThemeDocument[];
  initialJson: string;
}

const MAX_HISTORY = 60;

export function createDraftHistory(initial: ThemeDocument): DraftHistory {
  const snap = cloneDoc(initial);
  return { past: [], present: snap, future: [], initialJson: JSON.stringify(snap) };
}

export function pushDraft(h: DraftHistory, next: ThemeDocument): DraftHistory {
  const nextJson = JSON.stringify(next);
  if (nextJson === JSON.stringify(h.present)) return h;
  const past = [...h.past, cloneDoc(h.present)].slice(-MAX_HISTORY);
  return { ...h, past, present: cloneDoc(next), future: [] };
}

export function undoDraft(h: DraftHistory): DraftHistory {
  if (h.past.length === 0) return h;
  const prev = h.past[h.past.length - 1];
  return {
    ...h,
    past: h.past.slice(0, -1),
    present: prev,
    future: [cloneDoc(h.present), ...h.future].slice(0, MAX_HISTORY),
  };
}

export function redoDraft(h: DraftHistory): DraftHistory {
  if (h.future.length === 0) return h;
  const next = h.future[0];
  return {
    ...h,
    past: [...h.past, cloneDoc(h.present)].slice(-MAX_HISTORY),
    present: next,
    future: h.future.slice(1),
  };
}

export function isDraftDirty(h: DraftHistory): boolean {
  return JSON.stringify(h.present) !== h.initialJson;
}
