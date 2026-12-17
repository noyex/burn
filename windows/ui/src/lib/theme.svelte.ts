// Lays the active theme over the defaults in `theme.css` (Theme.swift on the Mac): colors, shape,
// fonts, extended styling (typography, spacing, borders, effects, motion, meters) and scoped overrides.

import { fileUrl, isTauri } from "./api";
import { setPatternsMotion, refreshPatternColors } from "./patternCanvas";
import type {
  CardColor,
  ThemeBackground,
  ThemeBorders,
  ThemeDensity,
  ThemeDisplayFontWeight,
  ThemeEffects,
  ThemeFontWeight,
  ThemeLook,
  ThemeMeters,
  ThemeMotion,
  ThemeMotionPreset,
  ThemeOverrides,
  ThemePaint,
  ThemeShadowLevel,
  ThemeSpacing,
  ThemeTypography,
} from "./types";

const CARD_COLORS: CardColor[] = ["coral", "mono", "lavender", "sky"];

export const DEFAULT_TYPOGRAPHY: ThemeTypography = {
  scale: 1,
  displayScale: 1,
  weight: "medium",
  displayWeight: "heavy",
  tabularNumbers: true,
};

export const DEFAULT_SPACING: ThemeSpacing = {
  density: "comfortable",
  padding: 12,
  itemGap: 8,
};

export const DEFAULT_BORDERS: ThemeBorders = {
  width: 0.5,
  style: "solid",
  color: "var(--hairline)",
  opacity: 1,
};

export const DEFAULT_EFFECTS: ThemeEffects = {
  shadow: "medium",
  shadowRadius: 20,
  shadowY: 4,
  shadowOpacity: 1,
  material: "solid",
  blur: 0,
  opacity: 1,
};

export const DEFAULT_MOTION: ThemeMotion = {
  preset: "standard",
  durationScale: 1,
  animatedPatterns: true,
  respectReduceMotion: true,
};

export const DEFAULT_METERS: ThemeMeters = {
  style: "bar",
  chartStyle: "bar",
  thickness: 6,
  radius: 999,
  trackOpacity: 0.16,
  showLabels: true,
};

export interface NormalizedThemeLook extends ThemeLook {
  typography: ThemeTypography;
  spacing: ThemeSpacing;
  borders: ThemeBorders;
  effects: ThemeEffects;
  motion: ThemeMotion;
  meters: ThemeMeters;
  overrides: ThemeOverrides;
}

export const DEFAULT_LOOK: NormalizedThemeLook = {
  light: {},
  dark: {},
  radius: 14,
  gap: 6,
  pill: 999,
  textFont: null,
  displayFont: null,
  backgrounds: {},
  typography: { ...DEFAULT_TYPOGRAPHY },
  spacing: { ...DEFAULT_SPACING },
  borders: { ...DEFAULT_BORDERS },
  effects: { ...DEFAULT_EFFECTS },
  motion: { ...DEFAULT_MOTION },
  meters: { ...DEFAULT_METERS },
  overrides: {},
};

export function normalizeLook(look: ThemeLook): NormalizedThemeLook {
  return {
    light: look.light ?? {},
    dark: look.dark ?? {},
    radius: look.radius ?? DEFAULT_LOOK.radius,
    gap: look.gap ?? DEFAULT_LOOK.gap,
    pill: look.pill ?? DEFAULT_LOOK.pill,
    textFont: look.textFont ?? null,
    displayFont: look.displayFont ?? null,
    backgrounds: look.backgrounds ?? {},
    typography: { ...DEFAULT_TYPOGRAPHY, ...(look.typography ?? {}) },
    spacing: { ...DEFAULT_SPACING, ...(look.spacing ?? {}) },
    borders: { ...DEFAULT_BORDERS, ...(look.borders ?? {}) },
    effects: { ...DEFAULT_EFFECTS, ...(look.effects ?? {}) },
    motion: { ...DEFAULT_MOTION, ...(look.motion ?? {}) },
    meters: { ...DEFAULT_METERS, ...(look.meters ?? {}) },
    overrides: look.overrides ?? {},
  };
}

export const theme = $state<{
  look: NormalizedThemeLook;
  dark: boolean;
  backgrounds: Record<string, ThemeBackground>;
  /** Whether a card color's ink is light, which picks the alert colors that read on it. */
  lightInk: Record<CardColor, boolean>;
  typography: ThemeTypography;
  spacing: ThemeSpacing;
  borders: ThemeBorders;
  effects: ThemeEffects;
  motion: ThemeMotion;
  meters: ThemeMeters;
}>({
  look: DEFAULT_LOOK,
  dark: false,
  backgrounds: {},
  lightInk: { coral: true, mono: true, lavender: false, sky: false },
  typography: { ...DEFAULT_TYPOGRAPHY },
  spacing: { ...DEFAULT_SPACING },
  borders: { ...DEFAULT_BORDERS },
  effects: { ...DEFAULT_EFFECTS },
  motion: { ...DEFAULT_MOTION },
  meters: { ...DEFAULT_METERS },
});

/** Variables set by the last theme, removed when the next one doesn't set them. */
let applied: string[] = [];

/** A family name as a CSS string. */
const family = (name: string) => `"${name.replace(/["\\]/g, "")}"`;

const BODY_WEIGHT: Record<ThemeFontWeight, number> = {
  regular: 400,
  medium: 500,
  semibold: 600,
  bold: 700,
};

const STRONG_WEIGHT: Record<ThemeFontWeight, number> = {
  regular: 600,
  medium: 700,
  semibold: 700,
  bold: 800,
};

const DISPLAY_WEIGHT: Record<ThemeDisplayFontWeight, number> = {
  medium: 500,
  semibold: 600,
  bold: 700,
  heavy: 800,
};

const DENSITY_SCALE: Record<ThemeDensity, number> = {
  compact: 0.84,
  comfortable: 1,
  spacious: 1.2,
};

const MOTION_PRESET_SCALE: Record<ThemeMotionPreset, number> = {
  none: 0,
  subtle: 1.35,
  standard: 1,
  snappy: 0.65,
};

const SHADOW_LEVEL_SCALE: Record<ThemeShadowLevel, number> = {
  none: 0,
  subtle: 0.45,
  medium: 1,
  strong: 1.5,
};

function mixOpacity(paint: string, opacity: number): string {
  const pct = Math.round(Math.max(0, Math.min(1, opacity)) * 100);
  if (pct >= 100) return paint;
  if (pct <= 0) return "transparent";
  return `color-mix(in srgb, ${paint} ${pct}%, transparent)`;
}

function buildShadowCss(effects: ThemeEffects): string {
  const mult = SHADOW_LEVEL_SCALE[effects.shadow] * Math.max(0, Math.min(1, effects.shadowOpacity));
  if (mult <= 0 || (effects.shadowRadius <= 0 && effects.shadowY === 0)) return "none";
  const r = Math.round(effects.shadowRadius * 10) / 10;
  const y = Math.round(effects.shadowY * 10) / 10;
  if (effects.shadow === "strong") {
    const base = mixOpacity("var(--shadow)", Math.min(1, effects.shadowOpacity));
    const deep = mixOpacity("var(--shadow)", Math.min(1, effects.shadowOpacity * 0.65));
    return `0 ${y}px ${r}px ${base}, 0 ${Math.round(y * 1.4)}px ${Math.round(r * 1.35)}px ${deep}`;
  }
  const color = mult >= 0.995 ? "var(--shadow)" : mixOpacity("var(--shadow)", mult);
  return `0 ${y}px ${r}px ${color}`;
}

function buildMaterialVars(effects: ThemeEffects): { opacity: string; backdrop: string; specular: string } {
  const baseOpacity = Math.max(0.2, Math.min(1, effects.opacity));
  if (effects.material === "glass") {
    const effOpacity = Math.max(0.2, Math.min(1, baseOpacity * 0.64));
    const blurPx = Math.max(18, effects.blur);
    return {
      opacity: String(Math.round(effOpacity * 1000) / 1000),
      backdrop: `blur(${blurPx}px) saturate(1.35)`,
      specular: "inset 0 1px 0 color-mix(in srgb, var(--raised) 42%, transparent)",
    };
  }
  if (effects.material === "translucent") {
    const effOpacity = Math.max(0.2, Math.min(1, baseOpacity * 0.8));
    const blurPx = Math.max(10, effects.blur);
    return {
      opacity: String(Math.round(effOpacity * 1000) / 1000),
      backdrop: `blur(${blurPx}px)`,
      specular: "none",
    };
  }
  return {
    opacity: String(Math.round(baseOpacity * 1000) / 1000),
    backdrop: effects.blur > 0 ? `blur(${effects.blur}px)` : "none",
    specular: "none",
  };
}

/** Converts a normalized ThemeLook into CSS custom properties for `:root` or a scoped subtree. */
export function lookToCssVars(input: ThemeLook, dark: boolean): Record<string, string> {
  const look = normalizeLook(input);
  const next: Record<string, string> = {};
  for (const [token, color] of Object.entries(dark ? look.dark : look.light)) next[`--${token}`] = color;

  next["--radius"] = `${look.radius}px`;
  next["--radius-small"] = `${Math.min(look.radius, 8)}px`;
  next["--gap"] = `${look.gap}px`;
  next["--pill"] = `${look.pill}px`;

  if (look.textFont) next["--theme-font"] = family(look.textFont);
  if (look.displayFont) next["--theme-font-display"] = family(look.displayFont);

  // Typography
  next["--type-scale"] = String(look.typography.scale);
  next["--display-scale"] = String(look.typography.displayScale);
  next["--font-weight"] = String(BODY_WEIGHT[look.typography.weight]);
  next["--font-weight-strong"] = String(STRONG_WEIGHT[look.typography.weight]);
  next["--font-display-weight"] = String(DISPLAY_WEIGHT[look.typography.displayWeight]);
  next["--tabular-nums"] = look.typography.tabularNumbers ? "tabular-nums" : "normal";

  // Spacing & density
  const dScale = DENSITY_SCALE[look.spacing.density];
  next["--density-scale"] = String(dScale);
  next["--block-padding"] = `${Math.round(look.spacing.padding * dScale * 10) / 10}px`;
  next["--item-gap"] = `${Math.round(look.spacing.itemGap * dScale * 10) / 10}px`;

  // Borders
  const borderWidth = look.borders.style === "none" ? 0 : look.borders.width;
  next["--border-width"] = `${borderWidth}px`;
  next["--border-style"] = look.borders.style;
  next["--border-color"] = mixOpacity(look.borders.color, look.borders.opacity);

  // Effects & material
  next["--block-shadow"] = buildShadowCss(look.effects);
  const mat = buildMaterialVars(look.effects);
  next["--surface-opacity"] = mat.opacity;
  next["--block-backdrop"] = mat.backdrop;
  next["--surface-specular"] = mat.specular;

  // Motion
  const reduced = typeof matchMedia === "function" && matchMedia("(prefers-reduced-motion: reduce)").matches;
  const motionScale =
    reduced && look.motion.respectReduceMotion
      ? 0
      : MOTION_PRESET_SCALE[look.motion.preset] * Math.max(0, Math.min(2, look.motion.durationScale));
  next["--motion-scale"] = String(Math.round(motionScale * 1000) / 1000);

  // Meters
  next["--meter-thickness"] = `${look.meters.thickness}px`;
  next["--meter-radius"] = `${look.meters.radius}px`;
  next["--meter-track-opacity"] = String(look.meters.trackOpacity);
  next["--meter-fill"] = look.meters.fill ?? "currentColor";
  next["--meter-track"] = look.meters.track ?? "currentColor";

  return next;
}

export function isCustomMeters(m: ThemeMeters): boolean {
  return (
    m.style !== DEFAULT_METERS.style ||
    m.thickness !== DEFAULT_METERS.thickness ||
    m.radius !== DEFAULT_METERS.radius ||
    m.trackOpacity !== DEFAULT_METERS.trackOpacity ||
    m.fill != null ||
    m.track != null
  );
}

export function applyTheme(raw: ThemeLook, dark: boolean) {
  const look = normalizeLook(raw);
  theme.look = look;
  theme.dark = dark;
  theme.backgrounds = look.backgrounds;
  theme.typography = look.typography;
  theme.spacing = look.spacing;
  theme.borders = look.borders;
  theme.effects = look.effects;
  theme.motion = look.motion;
  theme.meters = look.meters;

  setPatternsMotion({
    animatedPatterns: look.motion.animatedPatterns,
    respectReduceMotion: look.motion.respectReduceMotion,
    durationScale: look.motion.preset === "none" ? 0 : look.motion.durationScale,
  });

  if (typeof document === "undefined") return;
  const style = document.documentElement.style;
  const next = lookToCssVars(look, dark);

  for (const name of applied) if (!(name in next)) style.removeProperty(name);
  for (const [name, value] of Object.entries(next)) style.setProperty(name, value);
  applied = Object.keys(next);

  const computed = getComputedStyle(document.documentElement);
  document.documentElement.dataset.blocks = isLight(computed.getPropertyValue("--neutral")) ? "light" : "dark";
  for (const c of CARD_COLORS) theme.lightInk[c] = isLight(computed.getPropertyValue(`--${c}-ink`));
  refreshPatternColors();
}

/** WCAG relative luminance above one half, as `RGBA.isLight` on the Mac. Unreadable colors count as light. */
export function isLight(color: string): boolean {
  let hex = color.trim().replace(/^#/, "");
  if (hex.length === 3) hex = [...hex].map((c) => c + c).join("");
  if (!/^[0-9a-f]{6}([0-9a-f]{2})?$/i.test(hex)) return true;
  const linear = (i: number) => {
    const c = parseInt(hex.slice(i, i + 2), 16) / 255;
    return c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4;
  };
  return 0.2126 * linear(0) + 0.7152 * linear(2) + 0.0722 * linear(4) > 0.5;
}

/** `linear-gradient(...)` for a theme gradient; the angle means what it means in CSS. */
export function gradientCss(g: { colors: ThemePaint[]; angle: number }): string {
  return `linear-gradient(${g.angle}deg, ${g.colors.join(", ")})`;
}

/** URL of a background picture; supports local data/blob previews in Studio and asset URLs in Tauri. */
export function imageCss(image: { path: string; version: number }): string | null {
  if (/^(blob:|data:|https?:)/i.test(image.path)) return `url("${image.path}")`;
  if (!isTauri) return null;
  return `url("${fileUrl(image.path)}?v=${image.version}")`;
}

/**
 * Background layers that draw a pattern the way `PatternCanvas` does on the Mac: marks start half
 * a step in, `size` is the dot diameter or the line width.
 */
export function patternCss(p: NonNullable<ThemeBackground["pattern"]>): { image: string; size: string } {
  const c = p.color;
  const half = p.size / 2;
  // A quarter pixel of blend on each side stands in for antialiasing.
  const edge = (at: number) => `${c} ${Math.max(at - 0.25, 0)}px, transparent ${at + 0.25}px`;
  if (p.type === "dots") {
    return { image: `radial-gradient(circle at center, ${edge(half)})`, size: `${p.spacing}px ${p.spacing}px` };
  }
  if (p.type === "grid") {
    const line = (to: string) =>
      `linear-gradient(${to}, transparent calc(50% - ${half}px), ${c} calc(50% - ${half}px), ${c} calc(50% + ${half}px), transparent calc(50% + ${half}px))`;
    return { image: `${line("to right")}, ${line("to bottom")}`, size: `${p.spacing}px ${p.spacing}px` };
  }
  // Diagonals rising to the right, `spacing` apart along the horizontal; the first one runs
  // through the top left corner.
  const period = p.spacing / Math.SQRT2;
  return {
    image: `repeating-linear-gradient(135deg, ${c} 0, ${c} ${half}px, transparent ${half}px, transparent ${period - half}px, ${c} ${period - half}px, ${c} ${period}px)`,
    size: "auto",
  };
}
