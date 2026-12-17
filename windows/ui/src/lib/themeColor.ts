// Color math, built-in token catalog, WCAG contrast auditing, auto readable ink,
// palette shuffling with locks, light/dark variant generation and local image palette extraction.
// Uses numeric hex constants so CSS color literals remain centralized in `theme.css`.

export interface RgbaColor {
  /** 0..1 */
  r: number;
  g: number;
  b: number;
  a: number;
}

export type TokenGroup = "core" | "ink" | "chrome" | "alerts";

export interface TokenDescriptor {
  key: string;
  label: string;
  group: TokenGroup;
  light: [number, number] | null; // [rgb24, alpha] or null for system token
  dark: [number, number] | null;
  inkFor?: string;
  fillFor?: string;
}

export const TOKEN_CATALOG: readonly TokenDescriptor[] = [
  { key: "accent", label: "Accent", group: "core", light: [0xdff26b, 1], dark: [0xdff26b, 1], inkFor: "accent-ink" },
  { key: "coral", label: "Coral", group: "core", light: [0xd97757, 1], dark: [0xd97757, 1], inkFor: "coral-ink" },
  { key: "mono", label: "Mono", group: "core", light: [0x141414, 1], dark: [0xf2f1ee, 1], inkFor: "mono-ink" },
  { key: "lavender", label: "Lavender", group: "core", light: [0xc9c5ff, 1], dark: [0xc9c5ff, 1], inkFor: "lavender-ink" },
  { key: "sky", label: "Sky", group: "core", light: [0xb4ddf7, 1], dark: [0xb4ddf7, 1], inkFor: "sky-ink" },
  { key: "surface", label: "Surface", group: "core", light: [0xfbfaf8, 1], dark: [0x1f1d1b, 1] },
  { key: "neutral", label: "Neutral", group: "core", light: [0xece9e4, 1], dark: [0x252321, 1] },
  { key: "text", label: "Text", group: "core", light: [0x1c1a17, 1], dark: [0xf2efea, 1] },
  { key: "secondary", label: "Secondary", group: "core", light: [0x7a746c, 1], dark: [0x9c958c, 1] },
  { key: "base", label: "Base", group: "core", light: [0xf7f5f2, 1], dark: [0x161514, 1] },
  { key: "switcher", label: "Switcher", group: "core", light: [0x1c1a17, 1], dark: [0x2e2b28, 1], inkFor: "switcher-ink" },

  { key: "accent-ink", label: "Accent ink", group: "ink", light: [0x1a1d06, 1], dark: [0x1a1d06, 1], fillFor: "accent" },
  { key: "coral-ink", label: "Coral ink", group: "ink", light: [0xffffff, 1], dark: [0xffffff, 1], fillFor: "coral" },
  { key: "mono-ink", label: "Mono ink", group: "ink", light: [0xffffff, 1], dark: [0x141414, 1], fillFor: "mono" },
  { key: "lavender-ink", label: "Lavender ink", group: "ink", light: [0x1b1840, 1], dark: [0x1b1840, 1], fillFor: "lavender" },
  { key: "sky-ink", label: "Sky ink", group: "ink", light: [0x0c2c42, 1], dark: [0x0c2c42, 1], fillFor: "sky" },
  { key: "switcher-ink", label: "Switcher ink", group: "ink", light: [0xffffff, 1], dark: [0xffffff, 1], fillFor: "switcher" },

  { key: "neutral-hover", label: "Neutral hover", group: "chrome", light: [0xe3dfd9, 1], dark: [0x302d2b, 1] },
  { key: "raised", label: "Raised", group: "chrome", light: [0xffffff, 1], dark: [0x3d3936, 1] },
  { key: "hairline", label: "Hairline", group: "chrome", light: [0x000000, 0.04], dark: [0xffffff, 0.08] },
  { key: "shadow", label: "Shadow", group: "chrome", light: [0x000000, 0.16], dark: [0x000000, 0.4] },
  { key: "selection", label: "Selection", group: "chrome", light: null, dark: null },

  { key: "warn-on-light", label: "Warn on light", group: "alerts", light: [0xc25e00, 1], dark: [0xc25e00, 1] },
  { key: "full-on-light", label: "Full on light", group: "alerts", light: [0xd92d20, 1], dark: [0xd92d20, 1] },
  { key: "warn-on-dark", label: "Warn on dark", group: "alerts", light: [0xffb340, 1], dark: [0xffb340, 1] },
  { key: "full-on-dark", label: "Full on dark", group: "alerts", light: [0xff6b5e, 1], dark: [0xff6b5e, 1] },
  { key: "danger", label: "Danger", group: "alerts", light: [0xff3b30, 1], dark: [0xff453a, 1] },
  { key: "menubar-warn", label: "Taskbar warn", group: "alerts", light: null, dark: null },
  { key: "menubar-full", label: "Taskbar full", group: "alerts", light: null, dark: null },
];

export const PAINT_TOKEN_KEYS: readonly string[] = TOKEN_CATALOG.filter((t) => t.light != null).map((t) => t.key);

export const FILL_INK_PAIRS: ReadonlyArray<readonly [string, string]> = [
  ["accent", "accent-ink"],
  ["coral", "coral-ink"],
  ["mono", "mono-ink"],
  ["lavender", "lavender-ink"],
  ["sky", "sky-ink"],
  ["switcher", "switcher-ink"],
];

const TOKEN_MAP = new Map<string, TokenDescriptor>(TOKEN_CATALOG.map((t) => [t.key, t]));

const clamp01 = (v: number) => Math.max(0, Math.min(1, v));

export function rgb24ToRgba(rgb: number, alpha = 1): RgbaColor {
  return {
    r: ((rgb >> 16) & 0xff) / 255,
    g: ((rgb >> 8) & 0xff) / 255,
    b: (rgb & 0xff) / 255,
    a: clamp01(alpha),
  };
}

export function formatHex(c: RgbaColor): string {
  const byte = (v: number) =>
    Math.round(clamp01(v) * 255)
      .toString(16)
      .padStart(2, "0")
      .toUpperCase();
  const base = `#${byte(c.r)}${byte(c.g)}${byte(c.b)}`;
  return c.a < 0.999 ? `${base}${byte(c.a)}` : base;
}

export function parseHex(raw: string): RgbaColor | null {
  let clean = raw.trim();
  if (!clean.startsWith("#")) return null;
  clean = clean.slice(1);
  if (clean.length === 3) clean = [...clean].map((c) => c + c).join("");
  if (!/^[0-9a-f]{6}([0-9a-f]{2})?$/i.test(clean)) return null;
  const r = parseInt(clean.slice(0, 2), 16) / 255;
  const g = parseInt(clean.slice(2, 4), 16) / 255;
  const b = parseInt(clean.slice(4, 6), 16) / 255;
  const a = clean.length === 8 ? parseInt(clean.slice(6, 8), 16) / 255 : 1;
  return { r, g, b, a };
}

/** Strips alpha for native `<input type="color">` controls (which require 6-digit `#RRGGBB`). */
export function toOpaqueHex(hex: string): string {
  const parsed = parseHex(hex);
  if (!parsed) return formatHex(rgb24ToRgba(0x808080));
  return formatHex({ ...parsed, a: 1 });
}

export function builtinTokenHex(key: string, dark: boolean): string | null {
  const desc = TOKEN_MAP.get(key);
  if (!desc) return null;
  const pair = dark ? desc.dark : desc.light;
  if (!pair) return null;
  return formatHex(rgb24ToRgba(pair[0], pair[1]));
}

export function relativeLuminance(c: RgbaColor): number {
  const lin = (v: number) => (v <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4);
  return 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b);
}

/** Alpha-composites `fg` over `bg` in sRGB. */
export function compositeOver(fg: RgbaColor, bg: RgbaColor): RgbaColor {
  const a = fg.a + bg.a * (1 - fg.a);
  if (a <= 0) return { r: 0, g: 0, b: 0, a: 0 };
  return {
    r: (fg.r * fg.a + bg.r * bg.a * (1 - fg.a)) / a,
    g: (fg.g * fg.a + bg.g * bg.a * (1 - fg.a)) / a,
    b: (fg.b * fg.a + bg.b * bg.a * (1 - fg.a)) / a,
    a,
  };
}

/** WCAG 2.1 contrast ratio between 1 and 21. */
export function contrastRatio(fgHex: string, bgHex: string): number {
  const fgRaw = parseHex(fgHex);
  const bg = parseHex(bgHex);
  if (!fgRaw || !bg) return 1;
  const fg = fgRaw.a < 1 ? compositeOver(fgRaw, bg) : fgRaw;
  const l1 = relativeLuminance(fg);
  const l2 = relativeLuminance(bg);
  const hi = Math.max(l1, l2);
  const lo = Math.min(l1, l2);
  return (hi + 0.05) / (lo + 0.05);
}

const NEAR_DARK = rgb24ToRgba(0x141414);
const PURE_LIGHT = rgb24ToRgba(0xffffff);

/** Near-black or white, whichever reads better on `fillHex` (exact match to Rust `Rgba::readable_ink`). */
export function readableInk(fillHex: string): string {
  const bg = parseHex(fillHex);
  if (!bg) return formatHex(PURE_LIGHT);
  const lum = relativeLuminance(bg);
  const darkLum = relativeLuminance(NEAR_DARK);
  const onDark = (lum + 0.05) / (darkLum + 0.05);
  const onLight = 1.05 / (lum + 0.05);
  return onDark >= onLight ? formatHex(NEAR_DARK) : formatHex(PURE_LIGHT);
}

export interface ContrastWarning {
  fillToken: string;
  inkToken: string;
  label: string;
  fillHex: string;
  inkHex: string;
  ratio: number;
  minRatio: number;
  suggestedInk: string;
}

const CONTRAST_PAIRS: ReadonlyArray<{ fill: string; ink: string; label: string; min: number }> = [
  { fill: "accent", ink: "accent-ink", label: "Accent text", min: 4.5 },
  { fill: "coral", ink: "coral-ink", label: "Coral card", min: 4.5 },
  { fill: "mono", ink: "mono-ink", label: "Mono card", min: 4.5 },
  { fill: "lavender", ink: "lavender-ink", label: "Lavender card", min: 4.5 },
  { fill: "sky", ink: "sky-ink", label: "Sky card", min: 4.5 },
  { fill: "switcher", ink: "switcher-ink", label: "Tab switcher", min: 4.5 },
  { fill: "surface", ink: "text", label: "Surface text", min: 4.5 },
  { fill: "neutral", ink: "text", label: "Neutral text", min: 4.5 },
  { fill: "neutral", ink: "secondary", label: "Muted text", min: 3.2 },
];

/** Audits effective resolved colors for readability and returns every failing pair with a fix. */
export function auditContrast(overrides: Record<string, string>, dark: boolean): ContrastWarning[] {
  const resolve = (token: string) => overrides[token] ?? builtinTokenHex(token, dark) ?? formatHex(rgb24ToRgba(0x808080));
  const warnings: ContrastWarning[] = [];
  for (const pair of CONTRAST_PAIRS) {
    const fillHex = resolve(pair.fill);
    const inkHex = resolve(pair.ink);
    const ratio = contrastRatio(inkHex, fillHex);
    if (ratio < pair.min) {
      let suggestedInk = readableInk(fillHex);
      if (pair.ink === "secondary") {
        // Keep muted text softer than primary text while meeting readability.
        const bg = parseHex(fillHex);
        const target = parseHex(suggestedInk);
        if (bg && target) {
          suggestedInk = formatHex({
            r: bg.r * 0.28 + target.r * 0.72,
            g: bg.g * 0.28 + target.g * 0.72,
            b: bg.b * 0.28 + target.b * 0.72,
            a: 1,
          });
          if (contrastRatio(suggestedInk, fillHex) < pair.min) suggestedInk = readableInk(fillHex);
        }
      }
      warnings.push({
        fillToken: pair.fill,
        inkToken: pair.ink,
        label: pair.label,
        fillHex,
        inkHex,
        ratio: Math.round(ratio * 10) / 10,
        minRatio: pair.min,
        suggestedInk,
      });
    }
  }
  return warnings;
}

export function rgbToHsl(c: RgbaColor): { h: number; s: number; l: number } {
  const max = Math.max(c.r, c.g, c.b);
  const min = Math.min(c.r, c.g, c.b);
  const l = (max + min) / 2;
  if (max === min) return { h: 0, s: 0, l };
  const d = max - min;
  const s = l > 0.5 ? d / (2 - max - min) : d / (max + min);
  let h = 0;
  if (max === c.r) h = (c.g - c.b) / d + (c.g < c.b ? 6 : 0);
  else if (max === c.g) h = (c.b - c.r) / d + 2;
  else h = (c.r - c.g) / d + 4;
  return { h: (h * 60 + 360) % 360, s, l };
}

export function hslToRgb(h: number, s: number, l: number, a = 1): RgbaColor {
  const hue = ((h % 360) + 360) % 360;
  const sat = clamp01(s);
  const lig = clamp01(l);
  const c = (1 - Math.abs(2 * lig - 1)) * sat;
  const x = c * (1 - Math.abs(((hue / 60) % 2) - 1));
  const m = lig - c / 2;
  let r = 0;
  let g = 0;
  let b = 0;
  if (hue < 60) [r, g, b] = [c, x, 0];
  else if (hue < 120) [r, g, b] = [x, c, 0];
  else if (hue < 180) [r, g, b] = [0, c, x];
  else if (hue < 240) [r, g, b] = [0, x, c];
  else if (hue < 300) [r, g, b] = [x, 0, c];
  else [r, g, b] = [c, 0, x];
  return { r: r + m, g: g + m, b: b + m, a: clamp01(a) };
}

const hslHex = (h: number, s: number, l: number, a = 1) => formatHex(hslToRgb(h, s, l, a));

/** Nudges lightness slightly if needed so `readableInk(fill)` always clears WCAG AA (>= 4.6:1). */
function readableHslHex(h: number, s: number, l: number): string {
  let candidate = hslHex(h, s, l);
  if (contrastRatio(readableInk(candidate), candidate) >= 4.6) return candidate;
  const dir = l >= 0.5 ? 0.04 : -0.04;
  let cur = l;
  for (let i = 0; i < 10; i++) {
    cur = clamp01(cur + dir);
    candidate = hslHex(h, s, cur);
    if (contrastRatio(readableInk(candidate), candidate) >= 4.6) return candidate;
  }
  return candidate;
}

/** Deterministic pseudo-random generator when `seed` is passed (for tests), else `Math.random`. */
function makeRng(seed?: number): () => number {
  if (seed == null) return Math.random;
  let state = (Math.floor(seed) >>> 0) || 1;
  return () => {
    state = (state * 1664525 + 1013904223) >>> 0;
    return state / 0x100000000;
  };
}

/**
 * Generates a cohesive palette for the active appearance while keeping every token in `locked`
 * untouched and recomputing readable inks for unlocked pairs.
 */
export function shufflePalette(
  current: Record<string, string>,
  dark: boolean,
  locked: ReadonlySet<string>,
  seed?: number,
): Record<string, string> {
  const rand = makeRng(seed);
  const baseHue = rand() * 360;
  const harmony = Math.floor(rand() * 4);
  const offsets =
    harmony === 0
      ? [0, 32, 195, 225]
      : harmony === 1
        ? [0, 120, 240, 180]
        : harmony === 2
          ? [0, 150, 210, 35]
          : [0, 45, 165, 285];

  const neutralTint = 0.06 + rand() * 0.1;
  const next: Record<string, string> = {};
  const setIfUnlocked = (token: string, hex: string) => {
    if (locked.has(token)) {
      const keep = current[token] ?? builtinTokenHex(token, dark);
      if (keep) next[token] = keep;
    } else {
      next[token] = hex;
    }
  };

  if (dark) {
    setIfUnlocked("base", hslHex(baseHue, neutralTint, 0.08));
    setIfUnlocked("surface", hslHex(baseHue, neutralTint, 0.12));
    setIfUnlocked("neutral", hslHex(baseHue, neutralTint, 0.16));
    setIfUnlocked("neutral-hover", hslHex(baseHue, neutralTint, 0.21));
    setIfUnlocked("raised", hslHex(baseHue, neutralTint, 0.26));
    setIfUnlocked("text", hslHex(baseHue, 0.12, 0.94));
    setIfUnlocked("secondary", hslHex(baseHue, 0.09, 0.64));
    setIfUnlocked("switcher", hslHex(baseHue, neutralTint, 0.2));
    setIfUnlocked("mono", hslHex(baseHue, 0.08, 0.92));
  } else {
    setIfUnlocked("base", hslHex(baseHue, neutralTint, 0.96));
    setIfUnlocked("surface", hslHex(baseHue, neutralTint, 0.99));
    setIfUnlocked("neutral", hslHex(baseHue, neutralTint, 0.92));
    setIfUnlocked("neutral-hover", hslHex(baseHue, neutralTint, 0.87));
    setIfUnlocked("raised", hslHex(baseHue, 0.04, 1));
    setIfUnlocked("text", hslHex(baseHue, 0.14, 0.12));
    setIfUnlocked("secondary", hslHex(baseHue, 0.08, 0.44));
    setIfUnlocked("switcher", hslHex(baseHue, 0.15, 0.13));
    setIfUnlocked("mono", hslHex(baseHue, 0.1, 0.11));
  }

  const accentSat = 0.58 + rand() * 0.28;
  const accentLig = dark ? 0.56 + rand() * 0.18 : 0.62 + rand() * 0.2;
  setIfUnlocked("accent", readableHslHex(baseHue + offsets[0], accentSat, accentLig));
  setIfUnlocked("coral", readableHslHex(baseHue + offsets[1], 0.55 + rand() * 0.25, dark ? 0.52 + rand() * 0.12 : 0.54 + rand() * 0.12));
  setIfUnlocked("lavender", readableHslHex(baseHue + offsets[2], 0.5 + rand() * 0.3, dark ? 0.68 + rand() * 0.12 : 0.72 + rand() * 0.12));
  setIfUnlocked("sky", readableHslHex(baseHue + offsets[3], 0.52 + rand() * 0.25, dark ? 0.64 + rand() * 0.14 : 0.72 + rand() * 0.12));

  for (const [fill, ink] of FILL_INK_PAIRS) {
    const fillHex = next[fill] ?? current[fill] ?? builtinTokenHex(fill, dark);
    if (fillHex) setIfUnlocked(ink, readableInk(fillHex));
  }
  return next;
}

/**
 * Generates an ergonomic opposite appearance palette (dark from light, or light from dark)
 * preserving the source hue character while maintaining high readability.
 */
export function generateOppositeAppearance(
  sourceOverrides: Record<string, string>,
  sourceDark: boolean,
): Record<string, string> {
  const targetDark = !sourceDark;
  const get = (token: string) =>
    sourceOverrides[token] ?? builtinTokenHex(token, sourceDark) ?? formatHex(rgb24ToRgba(0x808080));
  const toHsl = (token: string) => {
    const c = parseHex(get(token)) ?? rgb24ToRgba(0x808080);
    return rgbToHsl(c);
  };

  const baseHsl = toHsl("surface");
  const tint = Math.min(0.18, baseHsl.s * 0.85);
  const out: Record<string, string> = {};

  if (targetDark) {
    out["base"] = hslHex(baseHsl.h, tint, 0.08);
    out["surface"] = hslHex(baseHsl.h, tint, 0.12);
    out["neutral"] = hslHex(baseHsl.h, tint, 0.16);
    out["neutral-hover"] = hslHex(baseHsl.h, tint, 0.21);
    out["raised"] = hslHex(baseHsl.h, tint, 0.27);
    out["text"] = hslHex(baseHsl.h, Math.min(0.14, tint), 0.94);
    out["secondary"] = hslHex(baseHsl.h, Math.min(0.1, tint), 0.65);
    out["switcher"] = hslHex(baseHsl.h, tint, 0.2);
    out["hairline"] = formatHex(rgb24ToRgba(0xffffff, 0.09));
    out["shadow"] = formatHex(rgb24ToRgba(0x000000, 0.42));
  } else {
    out["base"] = hslHex(baseHsl.h, tint, 0.96);
    out["surface"] = hslHex(baseHsl.h, tint, 0.99);
    out["neutral"] = hslHex(baseHsl.h, tint, 0.92);
    out["neutral-hover"] = hslHex(baseHsl.h, tint, 0.87);
    out["raised"] = hslHex(baseHsl.h, Math.min(0.06, tint), 1);
    out["text"] = hslHex(baseHsl.h, Math.min(0.16, tint + 0.04), 0.12);
    out["secondary"] = hslHex(baseHsl.h, Math.min(0.1, tint), 0.44);
    out["switcher"] = hslHex(baseHsl.h, Math.min(0.16, tint + 0.04), 0.13);
    out["hairline"] = formatHex(rgb24ToRgba(0x000000, 0.05));
    out["shadow"] = formatHex(rgb24ToRgba(0x000000, 0.16));
  }

  // Mono flips luminance between light and dark just like Burn's built-in mono card.
  const monoHsl = toHsl("mono");
  out["mono"] = hslHex(monoHsl.h, Math.min(0.12, monoHsl.s), targetDark ? 0.92 : 0.11);

  // Adapt chromatic slots gently for the target appearance while ensuring >= 4.6:1 readable ink.
  for (const slot of ["accent", "coral", "lavender", "sky"]) {
    const h = toHsl(slot);
    const adaptedL = targetDark ? Math.max(0.42, Math.min(0.76, h.l * 0.92)) : Math.max(0.44, Math.min(0.84, h.l * 1.05));
    const adaptedS = targetDark ? Math.min(0.88, h.s * 1.04) : Math.max(0.28, h.s * 0.96);
    out[slot] = readableHslHex(h.h, adaptedS, adaptedL);
  }

  for (const [fill, ink] of FILL_INK_PAIRS) {
    out[ink] = readableInk(out[fill]);
  }
  return out;
}

export interface ExtractedPalette {
  swatches: string[];
  light: Record<string, string>;
  dark: Record<string, string>;
}

/**
 * Extracts distinct dominant colors from an RGBA pixel buffer (0..255 per channel)
 * and builds ready-to-apply Light and Dark Burn palettes. Pure, deterministic, 100% local.
 */
export function extractPaletteFromRgba(pixels: Uint8ClampedArray | number[], width: number, height: number): ExtractedPalette {
  const buckets = new Map<number, { r: number; g: number; b: number; count: number }>();
  const total = Math.floor(Math.min(pixels.length / 4, width * height));
  const step = Math.max(1, Math.floor(total / 4096));

  for (let i = 0; i < total; i += step) {
    const idx = i * 4;
    const a = pixels[idx + 3] ?? 255;
    if (a < 128) continue;
    const r = pixels[idx] ?? 0;
    const g = pixels[idx + 1] ?? 0;
    const b = pixels[idx + 2] ?? 0;
    // 5-bit per channel quantization.
    const key = ((r >> 3) << 10) | ((g >> 3) << 5) | (b >> 3);
    const entry = buckets.get(key);
    if (entry) {
      entry.r += r;
      entry.g += g;
      entry.b += b;
      entry.count += 1;
    } else {
      buckets.set(key, { r, g, b, count: 1 });
    }
  }

  const candidates = [...buckets.values()]
    .map((b) => {
      const color: RgbaColor = { r: b.r / b.count / 255, g: b.g / b.count / 255, b: b.b / b.count / 255, a: 1 };
      const hsl = rgbToHsl(color);
      // Favor saturated, mid-lightness colors for chromatic slots alongside dominant coverage.
      const chromaScore = hsl.s * (1 - Math.abs(hsl.l - 0.55) * 1.4);
      const score = Math.log1p(b.count) * (0.45 + chromaScore * 1.8);
      return { color, hsl, count: b.count, score };
    })
    .sort((a, b) => b.score - a.score);

  const picked: typeof candidates = [];
  for (const c of candidates) {
    const distinct = picked.every((p) => {
      const dr = c.color.r - p.color.r;
      const dg = c.color.g - p.color.g;
      const db = c.color.b - p.color.b;
      return Math.hypot(dr, dg, db) > 0.18;
    });
    if (distinct) picked.push(c);
    if (picked.length >= 6) break;
  }

  if (picked.length === 0) {
    const fallback = rgb24ToRgba(0xd97757);
    picked.push({ color: fallback, hsl: rgbToHsl(fallback), count: 1, score: 1 });
  }

  const swatches = picked.map((p) => formatHex(p.color));
  const chromatic = [...picked].sort((a, b) => b.hsl.s - a.hsl.s);
  const primary = chromatic[0] ?? picked[0];
  const slotColor = (idx: number, hueFallback: number) => {
    const chosen = chromatic[idx];
    if (chosen && chosen.hsl.s > 0.14) return formatHex(chosen.color);
    return hslHex(primary.hsl.h + hueFallback, Math.max(0.45, primary.hsl.s), 0.62);
  };

  const baseHue = picked[0].hsl.h;
  const light: Record<string, string> = {
    base: hslHex(baseHue, 0.1, 0.96),
    surface: hslHex(baseHue, 0.08, 0.99),
    neutral: hslHex(baseHue, 0.1, 0.92),
    "neutral-hover": hslHex(baseHue, 0.1, 0.87),
    raised: hslHex(baseHue, 0.04, 1),
    text: hslHex(baseHue, 0.14, 0.12),
    secondary: hslHex(baseHue, 0.08, 0.44),
    switcher: hslHex(baseHue, 0.14, 0.14),
    accent: slotColor(0, 0),
    coral: slotColor(1, 35),
    lavender: slotColor(2, 165),
    sky: slotColor(3, 215),
    mono: hslHex(baseHue, 0.1, 0.12),
  };
  for (const [fill, ink] of FILL_INK_PAIRS) {
    light[ink] = readableInk(light[fill]);
  }
  const dark = generateOppositeAppearance(light, false);
  return { swatches, light, dark };
}

/** Extracts a Burn palette locally from a browser File (PNG/JPEG/WebP) using an offscreen canvas. */
export async function extractPaletteFromImageFile(file: File): Promise<ExtractedPalette> {
  const url = URL.createObjectURL(file);
  try {
    const img = await new Promise<HTMLImageElement>((resolve, reject) => {
      const el = new Image();
      el.onload = () => resolve(el);
      el.onerror = () => reject(new Error("Could not decode image"));
      el.src = url;
    });
    const maxDim = 64;
    const scale = Math.min(1, maxDim / Math.max(img.naturalWidth || 1, img.naturalHeight || 1));
    const width = Math.max(1, Math.round((img.naturalWidth || 1) * scale));
    const height = Math.max(1, Math.round((img.naturalHeight || 1) * scale));
    const canvas = document.createElement("canvas");
    canvas.width = width;
    canvas.height = height;
    const ctx = canvas.getContext("2d");
    if (!ctx) throw new Error("Canvas 2D context unavailable");
    ctx.drawImage(img, 0, 0, width, height);
    const data = ctx.getImageData(0, 0, width, height).data;
    return extractPaletteFromRgba(data, width, height);
  } finally {
    URL.revokeObjectURL(url);
  }
}
