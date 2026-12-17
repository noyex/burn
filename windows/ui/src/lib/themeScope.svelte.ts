// Scoped theme resolution and Svelte 5 context API for screens, widget types and widget instances.
// Mirrors PR #48 precedence: built-in defaults < global < screen < widget-type < widget-instance.
// Designed as a clean integration boundary for the upcoming Burn 2.0 layout grid.

import { getContext, setContext } from "svelte";
import { builtinTokenHex } from "./themeColor";
import {
  DEFAULT_BORDERS,
  DEFAULT_EFFECTS,
  DEFAULT_LOOK,
  DEFAULT_METERS,
  DEFAULT_MOTION,
  DEFAULT_SPACING,
  DEFAULT_TYPOGRAPHY,
  isLight,
  lookToCssVars,
  normalizeLook,
  theme,
  type NormalizedThemeLook,
} from "./theme.svelte";
import type {
  CardColor,
  ThemeBackground,
  ThemeOverrideLook,
  ThemeScopeContext,
} from "./types";

const SCOPE_KEY = Symbol("burn-theme-scope");

const CARD_COLORS: CardColor[] = ["coral", "mono", "lavender", "sky"];

const INK_PAIRS: ReadonlyArray<readonly [string, string]> = [
  ["accent", "accent-ink"],
  ["switcher", "switcher-ink"],
  ["coral", "coral-ink"],
  ["mono", "mono-ink"],
  ["lavender", "lavender-ink"],
  ["sky", "sky-ink"],
];

const DARK_INK_HEX = formatRgb24(0x141414);
const LIGHT_INK_HEX = formatRgb24(0xffffff);

function formatRgb24(rgb: number): string {
  return `#${rgb.toString(16).padStart(6, "0").toUpperCase()}`;
}

function parseHexLuminance(hex: string): number | null {
  let clean = hex.trim().replace(/^#/, "");
  if (clean.length === 3) clean = [...clean].map((c) => c + c).join("");
  if (!/^[0-9a-f]{6}([0-9a-f]{2})?$/i.test(clean)) return null;
  const linear = (i: number) => {
    const c = parseInt(clean.slice(i, i + 2), 16) / 255;
    return c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4;
  };
  return 0.2126 * linear(0) + 0.7152 * linear(2) + 0.0722 * linear(4);
}

/** Near-black or white ink matching Burn's `Rgba::readable_ink`. */
function readableInkHex(fillHex: string): string {
  const lum = parseHexLuminance(fillHex);
  if (lum == null) return LIGHT_INK_HEX;
  const darkLum = parseHexLuminance(DARK_INK_HEX) ?? 0.007;
  const onDark = (lum + 0.05) / (darkLum + 0.05);
  const onLight = 1.05 / (lum + 0.05);
  return onDark >= onLight ? DARK_INK_HEX : LIGHT_INK_HEX;
}

export type ScopeOrigin = "built-in" | "global" | `screen:${string}` | `widget-type:${string}` | `widget-instance:${string}`;

export interface ScopedThemeResolution {
  context: ThemeScopeContext;
  look: NormalizedThemeLook;
  /** Map from dotted field/section key (e.g. `shape.radius`, `light.coral`, `meters.style`) to origin scope. */
  origins: Record<string, ScopeOrigin>;
  hasOverrides: boolean;
}

function cloneLook(src: NormalizedThemeLook): NormalizedThemeLook {
  const backgrounds: Record<string, ThemeBackground> = {};
  for (const [slot, bg] of Object.entries(src.backgrounds)) {
    backgrounds[slot] = {
      ...(bg.gradient ? { gradient: { colors: [...bg.gradient.colors], angle: bg.gradient.angle } } : {}),
      ...(bg.image ? { image: { ...bg.image } } : {}),
      ...(bg.pattern ? { pattern: { ...bg.pattern } } : {}),
    };
  }
  return {
    light: { ...src.light },
    dark: { ...src.dark },
    radius: src.radius,
    gap: src.gap,
    pill: src.pill,
    textFont: src.textFont,
    displayFont: src.displayFont,
    backgrounds,
    typography: { ...src.typography },
    spacing: { ...src.spacing },
    borders: { ...src.borders },
    effects: { ...src.effects },
    motion: { ...src.motion },
    meters: { ...src.meters },
    overrides: {},
  };
}

function seedGlobalOrigins(base: NormalizedThemeLook): Record<string, ScopeOrigin> {
  const origins: Record<string, ScopeOrigin> = {};
  for (const token of Object.keys(base.light)) origins[`light.${token}`] = "global";
  for (const token of Object.keys(base.dark)) origins[`dark.${token}`] = "global";
  if (base.radius !== DEFAULT_LOOK.radius) origins["shape.radius"] = "global";
  if (base.gap !== DEFAULT_LOOK.gap) origins["shape.gap"] = "global";
  if (base.pill !== DEFAULT_LOOK.pill) origins["shape.pill"] = "global";
  if (base.textFont != null) origins["fonts.text"] = "global";
  if (base.displayFont != null) origins["fonts.display"] = "global";
  for (const [slot, bg] of Object.entries(base.backgrounds)) {
    if (bg.gradient) origins[`backgrounds.${slot}.gradient`] = "global";
    if (bg.image) origins[`backgrounds.${slot}.image`] = "global";
    if (bg.pattern) origins[`backgrounds.${slot}.pattern`] = "global";
  }
  if (base.typography.scale !== DEFAULT_TYPOGRAPHY.scale) origins["typography.scale"] = "global";
  if (base.typography.displayScale !== DEFAULT_TYPOGRAPHY.displayScale) origins["typography.display-scale"] = "global";
  if (base.typography.weight !== DEFAULT_TYPOGRAPHY.weight) origins["typography.weight"] = "global";
  if (base.typography.displayWeight !== DEFAULT_TYPOGRAPHY.displayWeight) origins["typography.display-weight"] = "global";
  if (base.typography.tabularNumbers !== DEFAULT_TYPOGRAPHY.tabularNumbers) origins["typography.tabular-numbers"] = "global";
  if (base.spacing.density !== DEFAULT_SPACING.density) origins["spacing.density"] = "global";
  if (base.spacing.padding !== DEFAULT_SPACING.padding) origins["spacing.padding"] = "global";
  if (base.spacing.itemGap !== DEFAULT_SPACING.itemGap) origins["spacing.item-gap"] = "global";
  if (base.borders.width !== DEFAULT_BORDERS.width) origins["borders.width"] = "global";
  if (base.borders.style !== DEFAULT_BORDERS.style) origins["borders.style"] = "global";
  if (base.borders.color !== DEFAULT_BORDERS.color) origins["borders.color"] = "global";
  if (base.borders.opacity !== DEFAULT_BORDERS.opacity) origins["borders.opacity"] = "global";
  if (base.effects.shadow !== DEFAULT_EFFECTS.shadow) origins["effects.shadow"] = "global";
  if (base.effects.shadowRadius !== DEFAULT_EFFECTS.shadowRadius) origins["effects.shadow-radius"] = "global";
  if (base.effects.shadowY !== DEFAULT_EFFECTS.shadowY) origins["effects.shadow-y"] = "global";
  if (base.effects.shadowOpacity !== DEFAULT_EFFECTS.shadowOpacity) origins["effects.shadow-opacity"] = "global";
  if (base.effects.material !== DEFAULT_EFFECTS.material) origins["effects.material"] = "global";
  if (base.effects.blur !== DEFAULT_EFFECTS.blur) origins["effects.blur"] = "global";
  if (base.effects.opacity !== DEFAULT_EFFECTS.opacity) origins["effects.opacity"] = "global";
  if (base.motion.preset !== DEFAULT_MOTION.preset) origins["motion.preset"] = "global";
  if (base.motion.durationScale !== DEFAULT_MOTION.durationScale) origins["motion.duration-scale"] = "global";
  if (base.motion.animatedPatterns !== DEFAULT_MOTION.animatedPatterns) origins["motion.animated-patterns"] = "global";
  if (base.motion.respectReduceMotion !== DEFAULT_MOTION.respectReduceMotion) origins["motion.respect-reduce-motion"] = "global";
  if (base.meters.style !== DEFAULT_METERS.style) origins["meters.style"] = "global";
  if (base.meters.chartStyle !== DEFAULT_METERS.chartStyle) origins["meters.chart-style"] = "global";
  if (base.meters.thickness !== DEFAULT_METERS.thickness) origins["meters.thickness"] = "global";
  if (base.meters.radius !== DEFAULT_METERS.radius) origins["meters.radius"] = "global";
  if (base.meters.trackOpacity !== DEFAULT_METERS.trackOpacity) origins["meters.track-opacity"] = "global";
  if (base.meters.showLabels !== DEFAULT_METERS.showLabels) origins["meters.show-labels"] = "global";
  if (base.meters.fill != null) origins["meters.fill"] = "global";
  if (base.meters.track != null) origins["meters.track"] = "global";
  return origins;
}

function applyResetTarget(target: string, resolved: NormalizedThemeLook, origins: Record<string, ScopeOrigin>) {
  const clearOrigin = (prefix: string) => {
    for (const k of Object.keys(origins)) {
      if (k === prefix || k.startsWith(`${prefix}.`)) delete origins[k];
    }
  };
  if (target === "all") {
    Object.assign(resolved, cloneLook(DEFAULT_LOOK));
    for (const k of Object.keys(origins)) delete origins[k];
    return;
  }
  if (target === "colors") {
    resolved.light = {};
    resolved.dark = {};
    clearOrigin("light");
    clearOrigin("dark");
    return;
  }
  if (target === "light") {
    resolved.light = {};
    clearOrigin("light");
    return;
  }
  if (target === "dark") {
    resolved.dark = {};
    clearOrigin("dark");
    return;
  }
  if (target.startsWith("colors.")) {
    const token = target.slice("colors.".length);
    delete resolved.light[token];
    delete resolved.dark[token];
    delete origins[`light.${token}`];
    delete origins[`dark.${token}`];
    return;
  }
  if (target.startsWith("light.")) {
    const token = target.slice("light.".length);
    delete resolved.light[token];
    delete origins[`light.${token}`];
    return;
  }
  if (target.startsWith("dark.")) {
    const token = target.slice("dark.".length);
    delete resolved.dark[token];
    delete origins[`dark.${token}`];
    return;
  }
  if (target === "shape") {
    resolved.radius = DEFAULT_LOOK.radius;
    resolved.gap = DEFAULT_LOOK.gap;
    resolved.pill = DEFAULT_LOOK.pill;
    clearOrigin("shape");
    return;
  }
  if (target === "shape.radius") {
    resolved.radius = DEFAULT_LOOK.radius;
    delete origins["shape.radius"];
    return;
  }
  if (target === "shape.gap") {
    resolved.gap = DEFAULT_LOOK.gap;
    delete origins["shape.gap"];
    return;
  }
  if (target === "shape.pill") {
    resolved.pill = DEFAULT_LOOK.pill;
    delete origins["shape.pill"];
    return;
  }
  if (target === "fonts") {
    resolved.textFont = null;
    resolved.displayFont = null;
    clearOrigin("fonts");
    return;
  }
  if (target === "fonts.text") {
    resolved.textFont = null;
    delete origins["fonts.text"];
    return;
  }
  if (target === "fonts.display") {
    resolved.displayFont = null;
    delete origins["fonts.display"];
    return;
  }
  if (target === "backgrounds") {
    resolved.backgrounds = {};
    clearOrigin("backgrounds");
    return;
  }
  if (target.startsWith("backgrounds.")) {
    const parts = target.split(".");
    const slot = parts[1];
    if (parts.length === 2 && slot) {
      delete resolved.backgrounds[slot];
      clearOrigin(`backgrounds.${slot}`);
    } else if (parts.length === 3 && slot && resolved.backgrounds[slot]) {
      const layer = parts[2] as "gradient" | "image" | "pattern";
      delete resolved.backgrounds[slot][layer];
      if (!resolved.backgrounds[slot].gradient && !resolved.backgrounds[slot].image && !resolved.backgrounds[slot].pattern) {
        delete resolved.backgrounds[slot];
      }
      delete origins[`backgrounds.${slot}.${layer}`];
    }
    return;
  }
  if (target === "typography") {
    resolved.typography = { ...DEFAULT_TYPOGRAPHY };
    clearOrigin("typography");
    return;
  }
  if (target === "typography.scale") {
    resolved.typography.scale = DEFAULT_TYPOGRAPHY.scale;
    delete origins[target];
  } else if (target === "typography.display-scale") {
    resolved.typography.displayScale = DEFAULT_TYPOGRAPHY.displayScale;
    delete origins[target];
  } else if (target === "typography.weight") {
    resolved.typography.weight = DEFAULT_TYPOGRAPHY.weight;
    delete origins[target];
  } else if (target === "typography.display-weight") {
    resolved.typography.displayWeight = DEFAULT_TYPOGRAPHY.displayWeight;
    delete origins[target];
  } else if (target === "typography.tabular-numbers") {
    resolved.typography.tabularNumbers = DEFAULT_TYPOGRAPHY.tabularNumbers;
    delete origins[target];
  } else if (target === "spacing") {
    resolved.spacing = { ...DEFAULT_SPACING };
    clearOrigin("spacing");
  } else if (target === "spacing.density") {
    resolved.spacing.density = DEFAULT_SPACING.density;
    delete origins[target];
  } else if (target === "spacing.padding") {
    resolved.spacing.padding = DEFAULT_SPACING.padding;
    delete origins[target];
  } else if (target === "spacing.item-gap") {
    resolved.spacing.itemGap = DEFAULT_SPACING.itemGap;
    delete origins[target];
  } else if (target === "borders") {
    resolved.borders = { ...DEFAULT_BORDERS };
    clearOrigin("borders");
  } else if (target === "borders.width") {
    resolved.borders.width = DEFAULT_BORDERS.width;
    delete origins[target];
  } else if (target === "borders.style") {
    resolved.borders.style = DEFAULT_BORDERS.style;
    delete origins[target];
  } else if (target === "borders.color") {
    resolved.borders.color = DEFAULT_BORDERS.color;
    delete origins[target];
  } else if (target === "borders.opacity") {
    resolved.borders.opacity = DEFAULT_BORDERS.opacity;
    delete origins[target];
  } else if (target === "effects") {
    resolved.effects = { ...DEFAULT_EFFECTS };
    clearOrigin("effects");
  } else if (target === "effects.shadow") {
    resolved.effects.shadow = DEFAULT_EFFECTS.shadow;
    delete origins[target];
  } else if (target === "effects.shadow-radius") {
    resolved.effects.shadowRadius = DEFAULT_EFFECTS.shadowRadius;
    delete origins[target];
  } else if (target === "effects.shadow-y") {
    resolved.effects.shadowY = DEFAULT_EFFECTS.shadowY;
    delete origins[target];
  } else if (target === "effects.shadow-opacity") {
    resolved.effects.shadowOpacity = DEFAULT_EFFECTS.shadowOpacity;
    delete origins[target];
  } else if (target === "effects.material") {
    resolved.effects.material = DEFAULT_EFFECTS.material;
    delete origins[target];
  } else if (target === "effects.blur") {
    resolved.effects.blur = DEFAULT_EFFECTS.blur;
    delete origins[target];
  } else if (target === "effects.opacity") {
    resolved.effects.opacity = DEFAULT_EFFECTS.opacity;
    delete origins[target];
  } else if (target === "motion") {
    resolved.motion = { ...DEFAULT_MOTION };
    clearOrigin("motion");
  } else if (target === "motion.preset") {
    resolved.motion.preset = DEFAULT_MOTION.preset;
    delete origins[target];
  } else if (target === "motion.duration-scale") {
    resolved.motion.durationScale = DEFAULT_MOTION.durationScale;
    delete origins[target];
  } else if (target === "motion.animated-patterns") {
    resolved.motion.animatedPatterns = DEFAULT_MOTION.animatedPatterns;
    delete origins[target];
  } else if (target === "motion.respect-reduce-motion") {
    resolved.motion.respectReduceMotion = DEFAULT_MOTION.respectReduceMotion;
    delete origins[target];
  } else if (target === "meters") {
    resolved.meters = { ...DEFAULT_METERS };
    clearOrigin("meters");
  } else if (target === "meters.style") {
    resolved.meters.style = DEFAULT_METERS.style;
    delete origins[target];
  } else if (target === "meters.chart-style") {
    resolved.meters.chartStyle = DEFAULT_METERS.chartStyle;
    delete origins[target];
  } else if (target === "meters.thickness") {
    resolved.meters.thickness = DEFAULT_METERS.thickness;
    delete origins[target];
  } else if (target === "meters.radius") {
    resolved.meters.radius = DEFAULT_METERS.radius;
    delete origins[target];
  } else if (target === "meters.track-opacity") {
    resolved.meters.trackOpacity = DEFAULT_METERS.trackOpacity;
    delete origins[target];
  } else if (target === "meters.show-labels") {
    resolved.meters.showLabels = DEFAULT_METERS.showLabels;
    delete origins[target];
  } else if (target === "meters.fill") {
    delete resolved.meters.fill;
    delete origins[target];
  } else if (target === "meters.track") {
    delete resolved.meters.track;
    delete origins[target];
  }
}

function applyOverrideLayer(
  layer: ThemeOverrideLook,
  origin: ScopeOrigin,
  resolved: NormalizedThemeLook,
  origins: Record<string, ScopeOrigin>,
) {
  for (const target of layer.resets ?? []) {
    applyResetTarget(target, resolved, origins);
  }
  if (layer.light) {
    for (const [token, hex] of Object.entries(layer.light)) {
      resolved.light[token] = hex;
      origins[`light.${token}`] = origin;
    }
    for (const [fill, ink] of INK_PAIRS) {
      if (layer.light[fill] && !layer.light[ink]) {
        resolved.light[ink] = readableInkHex(layer.light[fill]);
        origins[`light.${ink}`] = origin;
      }
    }
  }
  if (layer.dark) {
    for (const [token, hex] of Object.entries(layer.dark)) {
      resolved.dark[token] = hex;
      origins[`dark.${token}`] = origin;
    }
    for (const [fill, ink] of INK_PAIRS) {
      if (layer.dark[fill] && !layer.dark[ink]) {
        resolved.dark[ink] = readableInkHex(layer.dark[fill]);
        origins[`dark.${ink}`] = origin;
      }
    }
  }
  if (layer.radius != null) {
    resolved.radius = layer.radius;
    origins["shape.radius"] = origin;
  }
  if (layer.gap != null) {
    resolved.gap = layer.gap;
    origins["shape.gap"] = origin;
  }
  if (layer.pill != null) {
    resolved.pill = layer.pill;
    origins["shape.pill"] = origin;
  }
  if (layer.textFont != null) {
    resolved.textFont = layer.textFont;
    origins["fonts.text"] = origin;
    if (layer.displayFont == null && resolved.displayFont == null) {
      resolved.displayFont = layer.textFont;
      origins["fonts.display"] = origin;
    }
  }
  if (layer.displayFont != null) {
    resolved.displayFont = layer.displayFont;
    origins["fonts.display"] = origin;
  }
  if (layer.backgrounds) {
    for (const [slot, bg] of Object.entries(layer.backgrounds)) {
      const current = resolved.backgrounds[slot] ? { ...resolved.backgrounds[slot] } : {};
      if (bg.gradient) {
        current.gradient = { colors: [...bg.gradient.colors], angle: bg.gradient.angle };
        origins[`backgrounds.${slot}.gradient`] = origin;
      }
      if (bg.image) {
        current.image = { ...bg.image };
        origins[`backgrounds.${slot}.image`] = origin;
      }
      if (bg.pattern) {
        current.pattern = { ...bg.pattern };
        origins[`backgrounds.${slot}.pattern`] = origin;
      }
      resolved.backgrounds[slot] = current;
    }
  }
  if (layer.typography) {
    const t = layer.typography;
    if (t.scale != null) {
      resolved.typography.scale = t.scale;
      origins["typography.scale"] = origin;
    }
    if (t.displayScale != null) {
      resolved.typography.displayScale = t.displayScale;
      origins["typography.display-scale"] = origin;
    }
    if (t.weight != null) {
      resolved.typography.weight = t.weight;
      origins["typography.weight"] = origin;
    }
    if (t.displayWeight != null) {
      resolved.typography.displayWeight = t.displayWeight;
      origins["typography.display-weight"] = origin;
    }
    if (t.tabularNumbers != null) {
      resolved.typography.tabularNumbers = t.tabularNumbers;
      origins["typography.tabular-numbers"] = origin;
    }
  }
  if (layer.spacing) {
    const s = layer.spacing;
    if (s.density != null) {
      resolved.spacing.density = s.density;
      origins["spacing.density"] = origin;
    }
    if (s.padding != null) {
      resolved.spacing.padding = s.padding;
      origins["spacing.padding"] = origin;
    }
    if (s.itemGap != null) {
      resolved.spacing.itemGap = s.itemGap;
      origins["spacing.item-gap"] = origin;
    }
  }
  if (layer.borders) {
    const b = layer.borders;
    if (b.width != null) {
      resolved.borders.width = b.width;
      origins["borders.width"] = origin;
    }
    if (b.style != null) {
      resolved.borders.style = b.style;
      origins["borders.style"] = origin;
    }
    if (b.color != null) {
      resolved.borders.color = b.color;
      origins["borders.color"] = origin;
    }
    if (b.opacity != null) {
      resolved.borders.opacity = b.opacity;
      origins["borders.opacity"] = origin;
    }
  }
  if (layer.effects) {
    const e = layer.effects;
    if (e.shadow != null) {
      resolved.effects.shadow = e.shadow;
      origins["effects.shadow"] = origin;
    }
    if (e.shadowRadius != null) {
      resolved.effects.shadowRadius = e.shadowRadius;
      origins["effects.shadow-radius"] = origin;
    }
    if (e.shadowY != null) {
      resolved.effects.shadowY = e.shadowY;
      origins["effects.shadow-y"] = origin;
    }
    if (e.shadowOpacity != null) {
      resolved.effects.shadowOpacity = e.shadowOpacity;
      origins["effects.shadow-opacity"] = origin;
    }
    if (e.material != null) {
      resolved.effects.material = e.material;
      origins["effects.material"] = origin;
    }
    if (e.blur != null) {
      resolved.effects.blur = e.blur;
      origins["effects.blur"] = origin;
    }
    if (e.opacity != null) {
      resolved.effects.opacity = e.opacity;
      origins["effects.opacity"] = origin;
    }
  }
  if (layer.motion) {
    const m = layer.motion;
    if (m.preset != null) {
      resolved.motion.preset = m.preset;
      origins["motion.preset"] = origin;
    }
    if (m.durationScale != null) {
      resolved.motion.durationScale = m.durationScale;
      origins["motion.duration-scale"] = origin;
    }
    if (m.animatedPatterns != null) {
      resolved.motion.animatedPatterns = m.animatedPatterns;
      origins["motion.animated-patterns"] = origin;
    }
    if (m.respectReduceMotion != null) {
      resolved.motion.respectReduceMotion = m.respectReduceMotion;
      origins["motion.respect-reduce-motion"] = origin;
    }
  }
  if (layer.meters) {
    const m = layer.meters;
    if (m.style != null) {
      resolved.meters.style = m.style;
      origins["meters.style"] = origin;
    }
    if (m.chartStyle != null) {
      resolved.meters.chartStyle = m.chartStyle;
      origins["meters.chart-style"] = origin;
    }
    if (m.thickness != null) {
      resolved.meters.thickness = m.thickness;
      origins["meters.thickness"] = origin;
    }
    if (m.radius != null) {
      resolved.meters.radius = m.radius;
      origins["meters.radius"] = origin;
    }
    if (m.trackOpacity != null) {
      resolved.meters.trackOpacity = m.trackOpacity;
      origins["meters.track-opacity"] = origin;
    }
    if (m.showLabels != null) {
      resolved.meters.showLabels = m.showLabels;
      origins["meters.show-labels"] = origin;
    }
    if (m.fill != null) {
      resolved.meters.fill = m.fill;
      origins["meters.fill"] = origin;
    }
    if (m.track != null) {
      resolved.meters.track = m.track;
      origins["meters.track"] = origin;
    }
  }
}

/**
 * Resolves a global theme look for a target scope context in exact PR #48 order:
 * built-in defaults < global < screen < widget-type < widget-instance.
 */
export function resolveScopedLook(
  input: NormalizedThemeLook | Parameters<typeof normalizeLook>[0],
  context: ThemeScopeContext = {},
): ScopedThemeResolution {
  const base = normalizeLook(input);
  const resolved = cloneLook(base);
  const origins = seedGlobalOrigins(base);
  let hasOverrides = false;

  const overrides = base.overrides;
  if (
    context.screenFallback &&
    context.screenFallback !== context.screen &&
    overrides.screens?.[context.screenFallback]
  ) {
    hasOverrides = true;
    applyOverrideLayer(overrides.screens[context.screenFallback], `screen:${context.screenFallback}`, resolved, origins);
  }
  if (context.screen && overrides.screens?.[context.screen]) {
    hasOverrides = true;
    applyOverrideLayer(overrides.screens[context.screen], `screen:${context.screen}`, resolved, origins);
  }
  if (
    context.widgetTypeFallback &&
    context.widgetTypeFallback !== context.widgetType &&
    overrides.widgetTypes?.[context.widgetTypeFallback]
  ) {
    hasOverrides = true;
    applyOverrideLayer(
      overrides.widgetTypes[context.widgetTypeFallback],
      `widget-type:${context.widgetTypeFallback}`,
      resolved,
      origins,
    );
  }
  if (context.widgetType && overrides.widgetTypes?.[context.widgetType]) {
    hasOverrides = true;
    applyOverrideLayer(overrides.widgetTypes[context.widgetType], `widget-type:${context.widgetType}`, resolved, origins);
  }
  if (
    context.widgetInstanceFallback &&
    context.widgetInstanceFallback !== context.widgetInstance &&
    overrides.widgetInstances?.[context.widgetInstanceFallback]
  ) {
    hasOverrides = true;
    applyOverrideLayer(
      overrides.widgetInstances[context.widgetInstanceFallback],
      `widget-instance:${context.widgetInstanceFallback}`,
      resolved,
      origins,
    );
  }
  if (context.widgetInstance && overrides.widgetInstances?.[context.widgetInstance]) {
    hasOverrides = true;
    applyOverrideLayer(
      overrides.widgetInstances[context.widgetInstance],
      `widget-instance:${context.widgetInstance}`,
      resolved,
      origins,
    );
  }

  return { context, look: resolved, origins, hasOverrides };
}

/** Computes only the CSS custom properties that differ from the global look (or empty when none). */
export function scopedCssVars(
  baseLook: NormalizedThemeLook,
  resolution: ScopedThemeResolution,
  dark: boolean,
): Record<string, string> {
  if (!resolution.hasOverrides) return {};
  const globalVars = lookToCssVars(baseLook, dark);
  const scopedVars = lookToCssVars(resolution.look, dark);
  const diff: Record<string, string> = {};
  for (const [key, value] of Object.entries(scopedVars)) {
    if (globalVars[key] !== value) diff[key] = value;
  }
  // If a scope reset a token or font back to built-in default, restore the actual built-in value
  // (CSS `initial` on a custom property would make it invalid instead of built-in).
  for (const key of Object.keys(globalVars)) {
    if (!(key in scopedVars) && key.startsWith("--")) {
      if (key === "--theme-font" || key === "--theme-font-display") {
        diff[key] = "initial";
      } else {
        const builtin = builtinTokenHex(key.slice(2), dark);
        if (builtin) diff[key] = builtin;
      }
    }
  }
  return diff;
}

export function cssVarsToStyle(vars: Record<string, string>): string {
  return Object.entries(vars)
    .map(([k, v]) => `${k}: ${v}`)
    .join("; ");
}

/** Reads the enclosing Svelte theme scope context (empty at panel root). */
export function getThemeScope(): () => ThemeScopeContext {
  return getContext<() => ThemeScopeContext>(SCOPE_KEY) ?? (() => ({}));
}

/**
 * Sets a theme scope context for descendants, merging with any enclosing scope (so a widget inside
 * a screen inherits `screen` automatically). Call during component initialization.
 */
export function setThemeScope(local: () => ThemeScopeContext): () => ThemeScopeContext {
  const parent = getThemeScope();
  const merged = (): ThemeScopeContext => {
    const p = parent();
    const l = local();
    return {
      screen: l.screen ?? p.screen,
      screenFallback: l.screen !== undefined ? l.screenFallback : p.screenFallback,
      widgetType: l.widgetType ?? p.widgetType,
      widgetTypeFallback: l.widgetType !== undefined ? l.widgetTypeFallback : p.widgetTypeFallback,
      widgetInstance: l.widgetInstance ?? p.widgetInstance,
      widgetInstanceFallback: l.widgetInstance !== undefined ? l.widgetInstanceFallback : p.widgetInstanceFallback,
    };
  };
  setContext(SCOPE_KEY, merged);
  return merged;
}

/**
 * Reactive scoped theme hook for screens, widgets and upcoming grid tiles.
 * Resolves the active theme for the current (or merged local) scope context.
 */
export function useScopedTheme(local?: () => ThemeScopeContext | undefined) {
  const parent = getThemeScope();
  const context = $derived.by<ThemeScopeContext>(() => {
    const p = parent();
    const l = local?.() ?? {};
    return {
      screen: l.screen ?? p.screen,
      screenFallback: l.screen !== undefined ? l.screenFallback : p.screenFallback,
      widgetType: l.widgetType ?? p.widgetType,
      widgetTypeFallback: l.widgetType !== undefined ? l.widgetTypeFallback : p.widgetTypeFallback,
      widgetInstance: l.widgetInstance ?? p.widgetInstance,
      widgetInstanceFallback: l.widgetInstance !== undefined ? l.widgetInstanceFallback : p.widgetInstanceFallback,
    };
  });

  const resolution = $derived.by(() => resolveScopedLook(theme.look, context));
  const vars = $derived.by(() => scopedCssVars(theme.look, resolution, theme.dark));
  const style = $derived.by(() => cssVarsToStyle(vars));
  const lightInk = $derived.by<Record<CardColor, boolean>>(() => {
    if (!resolution.hasOverrides) return theme.lightInk;
    const palette = theme.dark ? resolution.look.dark : resolution.look.light;
    const next = { ...theme.lightInk };
    for (const c of CARD_COLORS) {
      const ink = palette[`${c}-ink`];
      if (ink) next[c] = isLight(ink);
    }
    return next;
  });

  return {
    get context() {
      return context;
    },
    get resolution() {
      return resolution;
    },
    get look() {
      return resolution.look;
    },
    get origins() {
      return resolution.origins;
    },
    get hasOverrides() {
      return resolution.hasOverrides;
    },
    get vars() {
      return vars;
    },
    get style() {
      return style;
    },
    get backgrounds() {
      return resolution.look.backgrounds;
    },
    get meters() {
      return resolution.look.meters;
    },
    get motion() {
      return resolution.look.motion;
    },
    get lightInk() {
      return lightInk;
    },
  };
}
