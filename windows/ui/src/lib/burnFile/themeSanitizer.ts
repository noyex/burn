/**
 * Strict allowlisted schema and sanitizer for Burn 2.0 themes (`docs/themes.md`) and tile styles.
 * Mirrors `Sources/Burn/Portable/BurnThemeSanitizer.swift`.
 */

import {
  BURN_FILE_FORMAT,
  BurnFileError,
  BurnIssueLog,
  burnPath,
  isHexColor,
  isPersonalInstanceKey,
  isSafeId,
  isShareableLabel,
  looksPersonal,
  round4,
  sortedKeys,
} from "./format";
import {
  isBurnJsonArray,
  isBurnJsonObject,
  type BurnJsonObject,
  type BurnJsonValue,
} from "./json";

type FieldRule =
  | { kind: "number"; min: number; max: number }
  | { kind: "choice"; options: ReadonlySet<string> }
  | { kind: "flag" }
  | { kind: "paint" };

export const BURN_THEME_COLOR_TOKENS: ReadonlySet<string> = new Set([
  "base",
  "neutral",
  "neutral-hover",
  "raised",
  "text",
  "secondary",
  "surface",
  "switcher",
  "switcher-ink",
  "hairline",
  "shadow",
  "accent",
  "accent-ink",
  "coral",
  "coral-ink",
  "mono",
  "mono-ink",
  "lavender",
  "lavender-ink",
  "sky",
  "sky-ink",
  "warn-on-light",
  "full-on-light",
  "warn-on-dark",
  "full-on-dark",
  "danger",
  "menubar-warn",
  "menubar-full",
  "selection",
]);

export const BURN_THEME_PLATFORM_TOKENS: ReadonlySet<string> = new Set([
  "menubar-warn",
  "menubar-full",
  "selection",
]);

export const BURN_THEME_BACKGROUND_SLOTS: ReadonlySet<string> = new Set([
  "accent",
  "coral",
  "mono",
  "lavender",
  "sky",
  "neutral",
  "surface",
]);

const COLOR_SECTIONS: ReadonlySet<string> = new Set(["colors", "light", "dark"]);
const FONT_KEYS: ReadonlySet<string> = new Set(["text", "display"]);
const OVERRIDE_SCOPES: ReadonlySet<string> = new Set([
  "screens",
  "widget-types",
  "widget-instances",
]);
const VALID_APPEARANCES: ReadonlySet<string> = new Set(["system", "light", "dark"]);

const FIELD_SECTIONS: Readonly<Record<string, Readonly<Record<string, FieldRule>>>> = {
  shape: {
    radius: { kind: "number", min: 0, max: 24 },
    gap: { kind: "number", min: 2, max: 12 },
    pill: { kind: "number", min: 0, max: 999 },
  },
  typography: {
    scale: { kind: "number", min: 0.75, max: 1.5 },
    "display-scale": { kind: "number", min: 0.75, max: 1.6 },
    weight: { kind: "choice", options: new Set(["regular", "medium", "semibold", "bold"]) },
    "display-weight": { kind: "choice", options: new Set(["medium", "semibold", "bold", "heavy"]) },
    "tabular-numbers": { kind: "flag" },
  },
  spacing: {
    density: { kind: "choice", options: new Set(["compact", "comfortable", "spacious"]) },
    padding: { kind: "number", min: 4, max: 28 },
    "item-gap": { kind: "number", min: 2, max: 20 },
  },
  borders: {
    width: { kind: "number", min: 0, max: 4 },
    style: { kind: "choice", options: new Set(["none", "solid", "dashed"]) },
    color: { kind: "paint" },
    opacity: { kind: "number", min: 0, max: 1 },
  },
  effects: {
    shadow: { kind: "choice", options: new Set(["none", "subtle", "medium", "strong"]) },
    "shadow-radius": { kind: "number", min: 0, max: 48 },
    "shadow-y": { kind: "number", min: -16, max: 24 },
    "shadow-opacity": { kind: "number", min: 0, max: 1 },
    material: { kind: "choice", options: new Set(["solid", "translucent", "glass"]) },
    blur: { kind: "number", min: 0, max: 40 },
    opacity: { kind: "number", min: 0.2, max: 1 },
  },
  motion: {
    preset: { kind: "choice", options: new Set(["none", "subtle", "standard", "snappy"]) },
    "duration-scale": { kind: "number", min: 0, max: 2 },
    "animated-patterns": { kind: "flag" },
    "respect-reduce-motion": { kind: "flag" },
  },
  meters: {
    style: { kind: "choice", options: new Set(["bar", "segmented", "ring", "minimal"]) },
    "chart-style": { kind: "choice", options: new Set(["bar", "line", "area", "spark"]) },
    thickness: { kind: "number", min: 2, max: 20 },
    radius: { kind: "number", min: 0, max: 999 },
    "track-opacity": { kind: "number", min: 0, max: 1 },
    "show-labels": { kind: "flag" },
    fill: { kind: "paint" },
    track: { kind: "paint" },
  },
};

const GRADIENT_FIELDS: Readonly<Record<string, FieldRule>> = {
  angle: { kind: "number", min: -360, max: 360 },
};

const PATTERN_FIELDS: Readonly<Record<string, FieldRule>> = {
  type: {
    kind: "choice",
    options: new Set(["dots", "grid", "lines", "wave", "level", "halftone", "rain"]),
  },
  color: { kind: "paint" },
  highlight: { kind: "paint" },
  opacity: { kind: "number", min: 0, max: 1 },
  spacing: { kind: "number", min: 3, max: 64 },
  size: { kind: "number", min: 0.5, max: 16 },
  fade: { kind: "choice", options: new Set(["top", "bottom"]) },
};

const STYLE_SECTIONS: ReadonlySet<string> = new Set([
  ...COLOR_SECTIONS,
  ...Object.keys(FIELD_SECTIONS),
  "fonts",
  "backgrounds",
]);

export function isThemePaint(value: string): boolean {
  return (
    isHexColor(value) ||
    (BURN_THEME_COLOR_TOKENS.has(value) && !BURN_THEME_PLATFORM_TOKENS.has(value))
  );
}

export function isThemeResetTarget(target: string): boolean {
  if (target === "all" || STYLE_SECTIONS.has(target)) return true;
  const parts = target.split(".");
  if (parts.length < 2) return false;
  const section = parts[0];
  if (COLOR_SECTIONS.has(section)) {
    return parts.length === 2 && BURN_THEME_COLOR_TOKENS.has(parts[1]);
  }
  if (section === "fonts") {
    return parts.length === 2 && FONT_KEYS.has(parts[1]);
  }
  if (section === "backgrounds") {
    if (!BURN_THEME_BACKGROUND_SLOTS.has(parts[1])) return false;
    return (
      parts.length === 2 ||
      (parts.length === 3 &&
        (parts[2] === "gradient" || parts[2] === "image" || parts[2] === "pattern"))
    );
  }
  if (Object.prototype.hasOwnProperty.call(FIELD_SECTIONS, section)) {
    const fields = FIELD_SECTIONS[section];
    return parts.length === 2 && Object.prototype.hasOwnProperty.call(fields, parts[1]);
  }
  return false;
}

export interface BurnThemeSanitizeOptions {
  /** Maps local widget ids or legacy instance keys (`account:<id>`, `group:<id>`, `member:<g>:<a>`) to anonymous ids. */
  widgetInstanceMap?: Readonly<Record<string, string>>;
}

export function sanitizeTheme(
  value: BurnJsonValue,
  path: string,
  log: BurnIssueLog,
  options: BurnThemeSanitizeOptions = {},
): BurnJsonObject {
  if (!isBurnJsonObject(value)) {
    throw new BurnFileError("invalidPayload", path, "Theme must be an object.");
  }
  const out: BurnJsonObject = {};
  for (const key of sortedKeys(value)) {
    const child = value[key];
    const childPath = burnPath(path, key);
    if (key === "name") {
      if (typeof child === "string" && isShareableLabel(child)) {
        out[key] = child;
      } else {
        log.add("invalidValue", childPath);
      }
    } else if (key === "overrides") {
      const overrides = sanitizeOverrides(child, childPath, options, log);
      if (overrides !== null) out[key] = overrides;
    } else if (STYLE_SECTIONS.has(key)) {
      const section = sanitizeSection(key, child, childPath, log);
      if (section !== null) out[key] = section;
    } else {
      log.add("droppedKey", childPath);
    }
  }
  return out;
}

export function sanitizeTileStyle(
  value: BurnJsonValue,
  path: string,
  log: BurnIssueLog,
): BurnJsonObject {
  if (!isBurnJsonObject(value)) {
    throw new BurnFileError("invalidPayload", path, "Tile style must be an object.");
  }
  const out: BurnJsonObject = {};
  for (const key of sortedKeys(value)) {
    const child = value[key];
    const childPath = burnPath(path, key);
    if (key === "surfaceToken") {
      if (
        typeof child === "string" &&
        BURN_THEME_COLOR_TOKENS.has(child) &&
        !BURN_THEME_PLATFORM_TOKENS.has(child)
      ) {
        out[key] = child;
      } else {
        log.add("invalidValue", childPath);
      }
    } else if (key === "appearance") {
      if (typeof child === "string" && VALID_APPEARANCES.has(child)) {
        out[key] = child;
      } else {
        log.add("invalidValue", childPath);
      }
    } else if (key === "layer") {
      const layer = sanitizeThemeLayer(child, childPath, log);
      if (layer !== null) out[key] = layer;
    } else {
      log.add("droppedKey", childPath);
    }
  }
  if (Object.keys(out).length === 0) {
    throw new BurnFileError("emptyPayload", path, "Tile style has no usable styling.");
  }
  return out;
}

export function sanitizeThemeLayer(
  value: BurnJsonValue,
  path: string,
  log: BurnIssueLog,
): BurnJsonObject | null {
  if (!isBurnJsonObject(value)) {
    log.add("invalidValue", path);
    return null;
  }
  const out: BurnJsonObject = {};
  for (const key of sortedKeys(value)) {
    const child = value[key];
    const childPath = burnPath(path, key);
    if (key === "reset") {
      const reset = sanitizeReset(child, childPath, log);
      if (reset !== null) out[key] = reset;
    } else if (STYLE_SECTIONS.has(key)) {
      const section = sanitizeSection(key, child, childPath, log);
      if (section !== null) out[key] = section;
    } else {
      log.add("droppedKey", childPath);
    }
  }
  return Object.keys(out).length === 0 ? null : out;
}

function sanitizeOverrides(
  value: BurnJsonValue,
  path: string,
  options: BurnThemeSanitizeOptions,
  log: BurnIssueLog,
): BurnJsonObject | null {
  if (!isBurnJsonObject(value)) {
    log.add("invalidValue", path);
    return null;
  }
  const instanceMap = options.widgetInstanceMap ?? {};
  const out: BurnJsonObject = {};
  for (const scope of sortedKeys(value)) {
    const scopePath = burnPath(path, scope);
    if (!OVERRIDE_SCOPES.has(scope)) {
      log.add("droppedKey", scopePath);
      continue;
    }
    const entries = value[scope];
    if (!isBurnJsonObject(entries)) {
      log.add("invalidValue", scopePath);
      continue;
    }
    const entryKeys = sortedKeys(entries);
    if (entryKeys.length > BURN_FILE_FORMAT.maxOverrideEntries) {
      throw new BurnFileError(
        "limitExceeded",
        scopePath,
        `More than ${BURN_FILE_FORMAT.maxOverrideEntries} override entries.`,
      );
    }
    const kept: BurnJsonObject = {};
    for (const id of entryKeys) {
      const entryPath = burnPath(scopePath, id);
      let targetId: string;
      if (scope === "widget-instances") {
        const mapped = Object.prototype.hasOwnProperty.call(instanceMap, id)
          ? instanceMap[id]
          : undefined;
        if (mapped !== undefined && isSafeId(mapped)) {
          if (mapped !== id) log.add("anonymizedAccount", entryPath);
          if (Object.prototype.hasOwnProperty.call(kept, mapped)) continue;
          targetId = mapped;
        } else if (isPersonalInstanceKey(id)) {
          log.add("anonymizedAccount", entryPath);
          continue;
        } else if (isSafeId(id) && !looksPersonal(id)) {
          targetId = id;
        } else {
          log.add("invalidValue", entryPath);
          continue;
        }
      } else {
        if (!isSafeId(id) || looksPersonal(id)) {
          log.add("invalidValue", entryPath);
          continue;
        }
        targetId = id;
      }
      const layer = sanitizeThemeLayer(entries[id], entryPath, log);
      if (layer !== null) kept[targetId] = layer;
    }
    if (Object.keys(kept).length > 0) out[scope] = kept;
  }
  return Object.keys(out).length === 0 ? null : out;
}

function sanitizeReset(
  value: BurnJsonValue,
  path: string,
  log: BurnIssueLog,
): BurnJsonValue | null {
  if (typeof value === "string") {
    if (isThemeResetTarget(value)) return value;
    log.add("invalidValue", path);
    return null;
  }
  if (!isBurnJsonArray(value) || value.length > BURN_FILE_FORMAT.maxListItems) {
    log.add("invalidValue", path);
    return null;
  }
  const kept: BurnJsonValue[] = [];
  for (let i = 0; i < value.length; i++) {
    const item = value[i];
    if (typeof item === "string" && isThemeResetTarget(item)) {
      kept.push(item);
    } else {
      log.add("invalidValue", burnPath(path, i));
    }
  }
  return kept.length === 0 ? null : kept;
}

function sanitizeSection(
  section: string,
  value: BurnJsonValue,
  path: string,
  log: BurnIssueLog,
): BurnJsonObject | null {
  if (!isBurnJsonObject(value)) {
    log.add("invalidValue", path);
    return null;
  }
  let out: BurnJsonObject = {};
  if (COLOR_SECTIONS.has(section)) {
    for (const token of sortedKeys(value)) {
      const tokenPath = burnPath(path, token);
      if (!BURN_THEME_COLOR_TOKENS.has(token)) {
        log.add("droppedKey", tokenPath);
        continue;
      }
      const color = value[token];
      if (
        typeof color === "string" &&
        (isHexColor(color) || (color === "system" && BURN_THEME_PLATFORM_TOKENS.has(token)))
      ) {
        out[token] = color;
      } else {
        log.add("invalidValue", tokenPath);
      }
    }
  } else if (section === "fonts") {
    for (const key of sortedKeys(value)) {
      const keyPath = burnPath(path, key);
      if (!FONT_KEYS.has(key)) {
        log.add("droppedKey", keyPath);
        continue;
      }
      const font = sanitizeFont(value[key], keyPath, log);
      if (font !== null) out[key] = font;
    }
  } else if (section === "backgrounds") {
    for (const slot of sortedKeys(value)) {
      const slotPath = burnPath(path, slot);
      if (!BURN_THEME_BACKGROUND_SLOTS.has(slot)) {
        log.add("droppedKey", slotPath);
        continue;
      }
      const bg = sanitizeBackground(value[slot], slotPath, log);
      if (bg !== null) out[slot] = bg;
    }
  } else if (Object.prototype.hasOwnProperty.call(FIELD_SECTIONS, section)) {
    out = sanitizeFields(value, FIELD_SECTIONS[section], path, log);
  }
  return Object.keys(out).length === 0 ? null : out;
}

function sanitizeFont(
  value: BurnJsonValue,
  path: string,
  log: BurnIssueLog,
): BurnJsonValue | null {
  if (typeof value === "string") {
    if (isShareableLabel(value)) return value;
    log.add("invalidValue", path);
    return null;
  }
  if (!isBurnJsonArray(value) || value.length > BURN_FILE_FORMAT.maxFonts) {
    log.add("invalidValue", path);
    return null;
  }
  const kept: BurnJsonValue[] = [];
  for (let i = 0; i < value.length; i++) {
    const item = value[i];
    if (typeof item === "string" && isShareableLabel(item)) {
      kept.push(item);
    } else {
      log.add("invalidValue", burnPath(path, i));
    }
  }
  return kept.length === 0 ? null : kept;
}

function sanitizeBackground(
  value: BurnJsonValue,
  path: string,
  log: BurnIssueLog,
): BurnJsonObject | null {
  if (!isBurnJsonObject(value)) {
    log.add("invalidValue", path);
    return null;
  }
  const out: BurnJsonObject = {};
  for (const key of sortedKeys(value)) {
    const child = value[key];
    const keyPath = burnPath(path, key);
    if (key === "image") {
      log.add("droppedImage", keyPath);
    } else if (key === "gradient") {
      if (!isBurnJsonObject(child)) {
        log.add("invalidValue", keyPath);
        continue;
      }
      const withoutColors: BurnJsonObject = {};
      for (const k of sortedKeys(child)) {
        if (k !== "colors") withoutColors[k] = child[k];
      }
      const kept = sanitizeFields(withoutColors, GRADIENT_FIELDS, keyPath, log);
      const colorsPath = burnPath(keyPath, "colors");
      const colors = child.colors;
      if (
        isBurnJsonArray(colors) &&
        colors.length >= 2 &&
        colors.length <= BURN_FILE_FORMAT.maxGradientColors &&
        colors.every((item) => typeof item === "string" && isThemePaint(item))
      ) {
        kept.colors = colors;
        out[key] = kept;
      } else {
        log.add("invalidValue", colorsPath);
      }
    } else if (key === "pattern") {
      if (!isBurnJsonObject(child)) {
        log.add("invalidValue", keyPath);
        continue;
      }
      const kept = sanitizeFields(child, PATTERN_FIELDS, keyPath, log);
      if (kept.type !== undefined) {
        out[key] = kept;
      } else {
        log.add("invalidValue", burnPath(keyPath, "type"));
      }
    } else {
      log.add("droppedKey", keyPath);
    }
  }
  return Object.keys(out).length === 0 ? null : out;
}

function sanitizeFields(
  object: BurnJsonObject,
  fields: Readonly<Record<string, FieldRule>>,
  path: string,
  log: BurnIssueLog,
): BurnJsonObject {
  const out: BurnJsonObject = {};
  for (const key of sortedKeys(object)) {
    const keyPath = burnPath(path, key);
    if (!Object.prototype.hasOwnProperty.call(fields, key)) {
      log.add("droppedKey", keyPath);
      continue;
    }
    const rule = fields[key];
    const value = object[key];
    switch (rule.kind) {
      case "number": {
        if (typeof value !== "number" || !Number.isFinite(value)) {
          log.add("invalidValue", keyPath);
          continue;
        }
        const clamped = Math.min(Math.max(value, rule.min), rule.max);
        if (clamped !== value) log.add("clamped", keyPath);
        out[key] = round4(clamped);
        break;
      }
      case "choice": {
        if (typeof value === "string" && rule.options.has(value)) {
          out[key] = value;
        } else {
          log.add("invalidValue", keyPath);
        }
        break;
      }
      case "flag": {
        if (typeof value === "boolean") {
          out[key] = value;
        } else {
          log.add("invalidValue", keyPath);
        }
        break;
      }
      case "paint": {
        if (typeof value === "string" && isThemePaint(value)) {
          out[key] = value;
        } else {
          log.add("invalidValue", keyPath);
        }
        break;
      }
    }
  }
  return out;
}
