/**
 * Strict, bounded JSON parsing and byte-identical canonical encoding for `.burn` files.
 * Mirrors `Sources/Burn/Portable/BurnJSON.swift`.
 */

import { BurnFileError, compareUtf16 } from "./format";

export type BurnJsonValue =
  | null
  | boolean
  | number
  | string
  | BurnJsonArray
  | BurnJsonObject;

export type BurnJsonArray = BurnJsonValue[];
export type BurnJsonObject = { [key: string]: BurnJsonValue };

export function isBurnJsonObject(value: BurnJsonValue | undefined): value is BurnJsonObject {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

export function isBurnJsonArray(value: BurnJsonValue | undefined): value is BurnJsonArray {
  return Array.isArray(value);
}

const UTF8_ENCODER = new TextEncoder();
const UTF8_DECODER = new TextDecoder("utf-8", { fatal: true });

/** Deepest bracket nesting outside of strings. Runs before JSON.parse so hostile input can't blow the stack. */
export function scanJsonDepth(bytes: Uint8Array): number {
  let depth = 0;
  let maxDepth = 0;
  let inString = false;
  let escaped = false;
  for (let i = 0; i < bytes.length; i++) {
    const byte = bytes[i];
    if (inString) {
      if (escaped) {
        escaped = false;
      } else if (byte === 0x5c) {
        escaped = true;
      } else if (byte === 0x22) {
        inString = false;
      }
      continue;
    }
    if (byte === 0x22) {
      inString = true;
    } else if (byte === 0x5b || byte === 0x7b) {
      depth += 1;
      if (depth > maxDepth) maxDepth = depth;
    } else if (byte === 0x5d || byte === 0x7d) {
      depth -= 1;
    }
  }
  return maxDepth;
}

/** Parses untrusted text or bytes with strict byte-size and nesting-depth bounds before JSON.parse. */
export function parseBurnJson(
  input: string | Uint8Array,
  maxBytes: number,
  maxDepth: number,
): BurnJsonValue {
  const bytes = typeof input === "string" ? UTF8_ENCODER.encode(input) : input;
  if (bytes.byteLength > maxBytes) {
    throw new BurnFileError("tooLarge", "", `File is larger than ${maxBytes} bytes.`);
  }
  const depth = scanJsonDepth(bytes);
  if (depth > maxDepth) {
    throw new BurnFileError("tooDeep", "", `JSON nests deeper than ${maxDepth} levels.`);
  }
  let text: string;
  if (typeof input === "string") {
    text = input;
  } else {
    try {
      text = UTF8_DECODER.decode(bytes);
    } catch {
      throw new BurnFileError("invalidJSON", "", "Not valid UTF-8 JSON.");
    }
  }
  let parsed: unknown;
  try {
    parsed = JSON.parse(text);
  } catch {
    throw new BurnFileError("invalidJSON", "", "Not valid JSON.");
  }
  return normalizeParsed(parsed);
}

function normalizeParsed(value: unknown): BurnJsonValue {
  if (value === null || typeof value === "boolean" || typeof value === "string") {
    return value;
  }
  if (typeof value === "number") {
    if (!Number.isFinite(value)) {
      throw new BurnFileError("invalidJSON", "", "Number out of range.");
    }
    return value;
  }
  if (Array.isArray(value)) {
    return value.map(normalizeParsed);
  }
  if (typeof value === "object") {
    const out: BurnJsonObject = Object.create(null) as BurnJsonObject;
    for (const [k, v] of Object.entries(value as Record<string, unknown>)) {
      if (v === undefined) continue;
      out[k] = normalizeParsed(v);
    }
    return out;
  }
  throw new BurnFileError("invalidJSON", "", "Unsupported JSON value.");
}

export function formatBurnNumber(value: number): string {
  if (Math.round(value) === value && Math.abs(value) < 1e15) {
    return String(value === 0 ? 0 : Math.trunc(value));
  }
  return String(value);
}

function encodeString(value: string): string {
  let out = '"';
  for (let i = 0; i < value.length; i++) {
    const code = value.charCodeAt(i);
    switch (code) {
      case 0x22:
        out += '\\"';
        break;
      case 0x5c:
        out += "\\\\";
        break;
      case 0x08:
        out += "\\b";
        break;
      case 0x0c:
        out += "\\f";
        break;
      case 0x0a:
        out += "\\n";
        break;
      case 0x0d:
        out += "\\r";
        break;
      case 0x09:
        out += "\\t";
        break;
      default:
        if (code < 0x20) {
          out += `\\u${code.toString(16).padStart(4, "0")}`;
        } else {
          out += value[i];
        }
    }
  }
  out += '"';
  return out;
}

function writeValue(value: BurnJsonValue, indent: number): string {
  if (value === null) return "null";
  if (typeof value === "boolean") return value ? "true" : "false";
  if (typeof value === "number") return formatBurnNumber(value);
  if (typeof value === "string") return encodeString(value);
  if (Array.isArray(value)) {
    if (value.length === 0) return "[]";
    const childIndent = "  ".repeat(indent + 1);
    const lines = value.map((item) => `${childIndent}${writeValue(item, indent + 1)}`);
    return `[\n${lines.join(",\n")}\n${"  ".repeat(indent)}]`;
  }
  const keys = Object.keys(value).sort(compareUtf16);
  if (keys.length === 0) return "{}";
  const childIndent = "  ".repeat(indent + 1);
  const lines = keys.map(
    (key) => `${childIndent}${encodeString(key)}: ${writeValue(value[key], indent + 1)}`,
  );
  return `{\n${lines.join(",\n")}\n${"  ".repeat(indent)}}`;
}

/**
 * Canonical pretty JSON: keys sorted by UTF-16 code units, two-space indent, trailing newline.
 * Produces byte-identical output to `BurnJSON.canonicalText()` in Swift.
 */
export function encodeBurnJson(value: BurnJsonValue): string {
  return `${writeValue(value, 0)}\n`;
}

export function encodeBurnJsonBytes(value: BurnJsonValue): Uint8Array {
  return UTF8_ENCODER.encode(encodeBurnJson(value));
}
