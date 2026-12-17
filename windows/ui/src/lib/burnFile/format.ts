/**
 * Constants, error/issue types, and deterministic text checks for the portable `.burn` format.
 * Mirrors `Sources/Burn/Portable/BurnFileFormat.swift` so macOS and Windows agree byte for byte.
 */

export const BURN_FILE_FORMAT = {
  formatName: "burn",
  currentVersion: 1,
  fileExtension: "burn",
  uniformTypeIdentifier: "app.burn.portable",
  mimeType: "application/vnd.burn+json",
  embeddedThemeId: "burn:embedded",
  maxBytes: 512 * 1024,
  maxDepth: 32,
  maxProfiles: 16,
  maxScreensPerProfile: 16,
  maxWidgetsPerScreen: 128,
  maxGroupsPerScreen: 32,
  maxOptionsPerWidget: 32,
  maxListItems: 32,
  maxLabelLength: 64,
  maxAccounts: 64,
  maxOverrideEntries: 64,
  maxGradientColors: 8,
  maxFonts: 4,
  maxOptionNumber: 1_000_000,
  maxScopeTokens: 8,
} as const;

export const BUILT_IN_THEME_NAMES: ReadonlySet<string> = new Set([
  "aurora",
  "canvas",
  "circuit",
  "ember",
  "frost",
  "glass",
  "glow-dots",
  "graphite",
  "midnight",
  "neon",
  "nyx",
  "obsidian",
  "paper",
  "pastel",
  "porcelain",
  "prism",
  "rain",
  "raster",
  "terminal",
  "tide",
  "titanium",
]);

export const KNOWN_PROVIDERS: ReadonlySet<string> = new Set([
  "claude",
  "codex",
  "cursor",
  "antigravity",
]);

export const SAFE_SETTINGS_SECTIONS: ReadonlySet<string> = new Set([
  "general",
  "providers",
  "themes",
  "layout",
]);

export type BurnFileKind = "theme" | "layout" | "profile" | "tileStyle";

export const BURN_FILE_KINDS: readonly BurnFileKind[] = [
  "theme",
  "layout",
  "profile",
  "tileStyle",
];

export function isBurnFileKind(value: string): value is BurnFileKind {
  return value === "theme" || value === "layout" || value === "profile" || value === "tileStyle";
}

export function payloadKeyForKind(kind: BurnFileKind): string {
  return kind;
}

export type BurnFileErrorCode =
  | "tooLarge"
  | "tooDeep"
  | "invalidJSON"
  | "notBurnFile"
  | "unsupportedVersion"
  | "invalidEnvelope"
  | "invalidPayload"
  | "limitExceeded"
  | "emptyPayload"
  | "unmappedAccount"
  | "unknownLocalAccount";

export class BurnFileError extends Error {
  readonly code: BurnFileErrorCode;
  readonly path: string;

  constructor(code: BurnFileErrorCode, path: string, message: string) {
    super(message);
    this.name = "BurnFileError";
    this.code = code;
    this.path = path;
  }
}

export type BurnFileIssueCode =
  | "droppedKey"
  | "invalidValue"
  | "clamped"
  | "droppedImage"
  | "droppedTitle"
  | "replacedName"
  | "renamedId"
  | "anonymizedAccount"
  | "droppedOption"
  | "deviceSettings"
  | "unusedAccount";

export interface BurnFileIssue {
  code: BurnFileIssueCode;
  path: string;
}

export class BurnIssueLog {
  private readonly items: BurnFileIssue[] = [];

  get issues(): readonly BurnFileIssue[] {
    return this.items;
  }

  add(code: BurnFileIssueCode, path: string): void {
    this.items.push({ code, path });
  }
}

export function burnPath(base: string, segment: string | number): string {
  if (typeof segment === "number") {
    return `${base}[${segment}]`;
  }
  return base.length === 0 ? segment : `${base}.${segment}`;
}

export function compareUtf16(lhs: string, rhs: string): number {
  if (lhs === rhs) return 0;
  return lhs < rhs ? -1 : 1;
}

export function sortedKeys(obj: Record<string, unknown>): string[] {
  return Object.keys(obj).sort(compareUtf16);
}

function isSpaceUnit(unit: number): boolean {
  return (
    unit === 0x20 ||
    unit === 0x09 ||
    unit === 0x0a ||
    unit === 0x0d ||
    unit === 0xa0 ||
    unit === 0x3000
  );
}

/** `[A-Za-z0-9][A-Za-z0-9._-]{0,63}` without `..`. */
export function isSafeId(value: string): boolean {
  if (value.length === 0 || value.length > BURN_FILE_FORMAT.maxLabelLength) return false;
  for (let i = 0; i < value.length; i++) {
    const unit = value.charCodeAt(i);
    const alnum =
      (unit >= 0x30 && unit <= 0x39) ||
      (unit >= 0x41 && unit <= 0x5a) ||
      (unit >= 0x61 && unit <= 0x7a);
    if (i === 0) {
      if (!alnum) return false;
    } else if (!(alnum || unit === 0x2e || unit === 0x5f || unit === 0x2d)) {
      return false;
    }
    if (i > 0 && unit === 0x2e && value.charCodeAt(i - 1) === 0x2e) {
      return false;
    }
  }
  return true;
}

/** Single safe id or comma-separated list of safe ids (for example `cpu,memory,disk`). */
export function isSafeScope(value: string): boolean {
  if (value.length === 0 || value.length > BURN_FILE_FORMAT.maxLabelLength) return false;
  const parts = value.split(",");
  if (parts.length > BURN_FILE_FORMAT.maxScopeTokens) return false;
  return parts.every(isSafeId);
}

/** SF Symbol style icon names: `[a-z0-9.]{1,64}` without `..`. */
export function isSafeIcon(value: string): boolean {
  if (value.length === 0 || value.length > BURN_FILE_FORMAT.maxLabelLength) return false;
  for (let i = 0; i < value.length; i++) {
    const unit = value.charCodeAt(i);
    if (!((unit >= 0x30 && unit <= 0x39) || (unit >= 0x61 && unit <= 0x7a) || unit === 0x2e)) {
      return false;
    }
    if (i > 0 && unit === 0x2e && value.charCodeAt(i - 1) === 0x2e) {
      return false;
    }
  }
  return true;
}

export function isHexColor(value: string): boolean {
  if ((value.length !== 7 && value.length !== 9) || value.charCodeAt(0) !== 0x23) return false;
  for (let i = 1; i < value.length; i++) {
    const u = value.charCodeAt(i);
    const hex =
      (u >= 0x30 && u <= 0x39) ||
      (u >= 0x41 && u <= 0x46) ||
      (u >= 0x61 && u <= 0x66);
    if (!hex) return false;
  }
  return true;
}

/** Non-empty, trimmed, at most 64 UTF-16 units, no control or bidirectional override characters. */
export function isCleanLabel(value: string): boolean {
  if (value.length === 0 || value.length > BURN_FILE_FORMAT.maxLabelLength) return false;
  if (isSpaceUnit(value.charCodeAt(0)) || isSpaceUnit(value.charCodeAt(value.length - 1))) {
    return false;
  }
  for (let i = 0; i < value.length; i++) {
    const u = value.charCodeAt(i);
    if (u < 0x20 || u === 0x7f || (u >= 0x80 && u <= 0x9f)) return false;
    if ((u >= 0x202a && u <= 0x202e) || (u >= 0x2066 && u <= 0x2069)) return false;
    if (u === 0x200e || u === 0x200f || u === 0xfeff) return false;
  }
  return true;
}

const BLOCKED_SCHEMES = ["javascript:", "data:", "vbscript:", "mailto:", "file:"];
const BLOCKED_PATH_FRAGMENTS = [
  "/users/",
  "/home/",
  "/var/",
  "/etc/",
  "/tmp/",
  "/library/",
  "/applications/",
];

/** True when text looks like an email, handle, URL, URI scheme, traversal or local file path. */
export function looksPersonal(value: string): boolean {
  if (
    value.includes("@") ||
    value.includes("://") ||
    value.includes("\\") ||
    value.includes("..")
  ) {
    return true;
  }
  if (value.startsWith("/") || value.startsWith("~") || value.startsWith("./")) {
    return true;
  }
  const lower = value.toLowerCase();
  if (BLOCKED_SCHEMES.some((scheme) => lower.startsWith(scheme))) return true;
  if (BLOCKED_PATH_FRAGMENTS.some((frag) => lower.includes(frag))) return true;
  if (
    value.length >= 3 &&
    value.charCodeAt(1) === 0x3a &&
    (value.charCodeAt(2) === 0x2f || value.charCodeAt(2) === 0x5c)
  ) {
    const first = value.charCodeAt(0);
    if ((first >= 0x41 && first <= 0x5a) || (first >= 0x61 && first <= 0x7a)) {
      return true;
    }
  }
  return false;
}

export function isPositiveIntegerString(value: string): boolean {
  if (value.length === 0) return false;
  const first = value.charCodeAt(0);
  if (first < 0x31 || first > 0x39) return false;
  for (let i = 1; i < value.length; i++) {
    const u = value.charCodeAt(i);
    if (u < 0x30 || u > 0x39) return false;
  }
  return true;
}

export function isAnonymousAccountWidgetId(value: string): boolean {
  const prefixes = ["widget-account-", "widget-group-", "account-group-", "account-"];
  for (const prefix of prefixes) {
    if (value.startsWith(prefix)) {
      if (isPositiveIntegerString(value.slice(prefix.length))) return true;
    }
  }
  return false;
}

/** True when an id looks like a legacy or canonical account/group override key rather than an anonymous placeholder. */
export function isPersonalInstanceKey(value: string): boolean {
  const lower = value.toLowerCase();
  if (lower.startsWith("account:") || lower.startsWith("group:") || lower.startsWith("member:")) {
    return true;
  }
  if (isAnonymousAccountWidgetId(lower)) return false;
  if (
    lower.includes("-account-") ||
    lower.includes("-group-") ||
    lower.includes("_account_") ||
    lower.includes("_group_")
  ) {
    return true;
  }
  return false;
}

export function isShareableLabel(value: string): boolean {
  return isCleanLabel(value) && !looksPersonal(value);
}

export function nextNumberedId(prefix: string, existing: ReadonlySet<string>): string {
  let index = 1;
  while (existing.has(`${prefix}-${index}`)) {
    index += 1;
  }
  return `${prefix}-${index}`;
}

export function slugifyThemeId(name: string, existing: ReadonlySet<string>): string {
  let slug = "";
  let prevDash = false;
  const lower = name.toLowerCase();
  for (let i = 0; i < lower.length; i++) {
    const u = lower.charCodeAt(i);
    const alnum = (u >= 0x30 && u <= 0x39) || (u >= 0x61 && u <= 0x7a);
    if (alnum) {
      slug += lower[i];
      prevDash = false;
    } else if (slug.length > 0 && !prevDash) {
      slug += "-";
      prevDash = true;
    }
    if (slug.length >= 48) break;
  }
  while (slug.endsWith("-")) slug = slug.slice(0, -1);
  if (slug.length === 0) slug = "imported-theme";

  const isBlocked = (id: string) => existing.has(id) || BUILT_IN_THEME_NAMES.has(id);
  if (!isBlocked(slug)) return slug;
  if (BUILT_IN_THEME_NAMES.has(slug) && !isBlocked(`${slug}-imported`)) {
    return `${slug}-imported`;
  }
  let suffix = 2;
  while (isBlocked(`${slug}-${suffix}`)) {
    suffix += 1;
  }
  return `${slug}-${suffix}`;
}

export function round4(value: number): number {
  const scaled = Math.floor(value * 10000 + 0.5) / 10000;
  return scaled === 0 ? 0 : scaled;
}
