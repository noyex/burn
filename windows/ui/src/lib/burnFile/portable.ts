/**
 * Portable `.burn` export, inspection, preview, explicit account remapping, and materialization API
 * for Windows UI (`windows/ui`). Mirrors `Sources/Burn/Portable/BurnPortableFile.swift`.
 */

import {
  DEFAULT_SHELF_SEMANTICS,
  LAYOUT_SCHEMA_VERSION,
  LayoutError,
  encodeLayoutDocument,
  nextStableId,
  normalizeLayoutDocument,
  type LayoutDocument,
  type LayoutProfile,
  type LayoutThemeAppearance,
  type ShelfSemantics,
} from "../layoutEngine";
import {
  BURN_FILE_FORMAT,
  BurnFileError,
  BurnIssueLog,
  KNOWN_PROVIDERS,
  burnPath,
  compareUtf16,
  isBurnFileKind,
  isSafeId,
  isShareableLabel,
  payloadKeyForKind,
  slugifyThemeId,
  sortedKeys,
  type BurnFileIssue,
  type BurnFileKind,
} from "./format";
import {
  encodeBurnJson,
  encodeBurnJsonBytes,
  isBurnJsonArray,
  isBurnJsonObject,
  parseBurnJson,
  type BurnJsonObject,
  type BurnJsonValue,
} from "./json";
import {
  BurnLayoutSanitizer,
  accountSlotKey,
  type BurnAccountSlot,
  type BurnAccountSlotKind,
} from "./layoutSanitizer";
import { sanitizeTheme, sanitizeTileStyle } from "./themeSanitizer";

export interface BurnAccountDescriptor {
  id: string;
  kind: BurnAccountSlotKind;
  provider?: string;
  widgetCount: number;
}

export interface BurnTileStylePayload {
  surfaceToken?: string;
  appearance?: LayoutThemeAppearance;
  layer?: BurnJsonObject;
}

export interface BurnPortableDocument {
  version: number;
  kind: BurnFileKind;
  name: string;
  accounts: BurnAccountDescriptor[];
  theme?: BurnJsonObject;
  layout?: BurnJsonObject;
  profile?: BurnJsonObject;
  tileStyle?: BurnTileStylePayload;
  canonicalJSON: BurnJsonObject;
}

export interface BurnExportResult {
  document: BurnPortableDocument;
  text: string;
  bytes: Uint8Array;
  issues: BurnFileIssue[];
  /** Local slot key (`account:<id>` / `accountGroup:<id>`) -> anonymous placeholder id. */
  accountPlaceholders: Record<string, string>;
  /** Local widget id -> exported widget id. */
  widgetIdMap: Record<string, string>;
}

export interface BurnTileStyleSummary {
  surfaceToken?: string;
  appearance?: LayoutThemeAppearance;
  hasLayer: boolean;
  layerSections: string[];
}

export interface BurnImportPreview {
  kind: BurnFileKind;
  version: number;
  name: string;
  includesEmbeddedTheme: boolean;
  profileCount: number;
  screenCount: number;
  widgetCount: number;
  groupCount: number;
  themeSections: string[];
  tileStyleSummary?: BurnTileStyleSummary;
  requiredAccountMappings: BurnAccountDescriptor[];
  requiresAccountMapping: boolean;
  issues: BurnFileIssue[];
}

export interface BurnDecodedImport {
  document: BurnPortableDocument;
  preview: BurnImportPreview;
}

export type BurnFileVersionProbe =
  | { status: "supported"; version: number; kind: BurnFileKind }
  | { status: "newerVersion"; version: number }
  | { status: "unsupportedVersion"; version: number }
  | { status: "invalid"; error: BurnFileError };

export interface BurnLocalAccount {
  id: string;
  kind: BurnAccountSlotKind;
  provider?: string;
}

export interface BurnAccountMapping {
  accounts: Readonly<Record<string, string>>;
  accountGroups: Readonly<Record<string, string>>;
}

export const EMPTY_BURN_ACCOUNT_MAPPING: BurnAccountMapping = {
  accounts: {},
  accountGroups: {},
};

export type BurnLayoutImportStrategy = "replaceDocument" | "appendProfiles";

export interface BurnThemeImportPlan {
  suggestedThemeId: string;
  themeJSON: BurnJsonObject;
  themeText: string;
  themeBytes: Uint8Array;
}

export interface BurnLayoutImportPlan {
  document: LayoutDocument;
  importedProfileIds: string[];
}

export interface BurnProfileImportPlan {
  document: LayoutDocument;
  importedProfileId: string;
  embeddedTheme?: BurnThemeImportPlan;
}

export interface BurnTileStyleImportPlan {
  document: LayoutDocument;
  targetWidgetId: string;
  widgetInstanceOverride?: BurnJsonObject;
}

// MARK: - Export API

export function exportThemeBurnFile(
  rawTheme: string | Uint8Array | BurnJsonValue,
  options: { name?: string } = {},
): BurnExportResult {
  const parsed =
    typeof rawTheme === "string" || rawTheme instanceof Uint8Array
      ? parseBurnJson(rawTheme, BURN_FILE_FORMAT.maxBytes, BURN_FILE_FORMAT.maxDepth)
      : rawTheme;
  const log = new BurnIssueLog();
  const sanitized = sanitizeTheme(parsed, "theme", log);
  ensureNonEmptyTheme(sanitized, "theme");

  const displayName = resolveExportName(
    options.name,
    typeof sanitized.name === "string" ? sanitized.name : undefined,
    "Burn Theme",
    log,
  );
  const envelope = buildEnvelope({ kind: "theme", name: displayName, accounts: [], theme: sanitized });
  const doc: BurnPortableDocument = {
    version: BURN_FILE_FORMAT.currentVersion,
    kind: "theme",
    name: displayName,
    accounts: [],
    theme: sanitized,
    canonicalJSON: envelope,
  };
  return finalizeExport(doc, log.issues, {}, {});
}

export function exportLayoutBurnFile(
  document: LayoutDocument,
  options: { name?: string; localAccountProviders?: Readonly<Record<string, string>> } = {},
): BurnExportResult {
  const normalized = normalizeLayoutDocument(document);
  const rawJSON = parseBurnJson(
    encodeLayoutDocument(normalized, false),
    BURN_FILE_FORMAT.maxBytes,
    BURN_FILE_FORMAT.maxDepth,
  );
  if (!isBurnJsonObject(rawJSON)) {
    throw new BurnFileError("invalidPayload", "layout", "Layout must be an object.");
  }
  const layoutInput: BurnJsonObject = {
    activeProfileId: rawJSON.activeProfileId ?? "",
    profiles: rawJSON.profiles ?? [],
  };
  const sanitizer = new BurnLayoutSanitizer(
    "export",
    false,
    options.localAccountProviders ?? {},
  );
  const sanitizedLayout = sanitizer.sanitizeLayout(layoutInput, "layout");
  const log = new BurnIssueLog();
  for (const issue of sanitizer.issues) log.add(issue.code, issue.path);

  const descriptors = buildExportAccountDescriptors(sanitizer);
  const displayName = resolveExportName(options.name, undefined, "Burn Layout", log);
  const envelope = buildEnvelope({
    kind: "layout",
    name: displayName,
    accounts: descriptors,
    layout: sanitizedLayout,
  });
  const doc: BurnPortableDocument = {
    version: BURN_FILE_FORMAT.currentVersion,
    kind: "layout",
    name: displayName,
    accounts: descriptors,
    layout: sanitizedLayout,
    canonicalJSON: envelope,
  };
  return finalizeExport(
    doc,
    log.issues,
    Object.fromEntries(sanitizer.accountPlaceholders.entries()),
    { ...sanitizer.widgetIdMap },
  );
}

export function exportProfileBurnFile(
  profile: LayoutProfile,
  options: {
    theme?: string | Uint8Array | BurnJsonValue;
    name?: string;
    localAccountProviders?: Readonly<Record<string, string>>;
  } = {},
): BurnExportResult {
  const normalizedDoc = normalizeLayoutDocument({
    schemaVersion: LAYOUT_SCHEMA_VERSION,
    documentId: "export-temp",
    activeProfileId: profile.id,
    profiles: [profile],
  });
  const normalizedProfile = normalizedDoc.profiles[0];
  const rawProfileJSON = parseBurnJson(
    JSON.stringify(normalizedProfile),
    BURN_FILE_FORMAT.maxBytes,
    BURN_FILE_FORMAT.maxDepth,
  );

  const hasTheme = options.theme !== undefined;
  const parsedTheme =
    options.theme === undefined
      ? undefined
      : typeof options.theme === "string" || options.theme instanceof Uint8Array
        ? parseBurnJson(options.theme, BURN_FILE_FORMAT.maxBytes, BURN_FILE_FORMAT.maxDepth)
        : options.theme;

  const sanitizer = new BurnLayoutSanitizer(
    "export",
    hasTheme,
    options.localAccountProviders ?? {},
  );
  let sanitizedProfile = sanitizer.sanitizeProfile(rawProfileJSON, "profile");
  const log = new BurnIssueLog();
  for (const issue of sanitizer.issues) log.add(issue.code, issue.path);

  let sanitizedTheme: BurnJsonObject | undefined;
  if (parsedTheme !== undefined) {
    sanitizedTheme = sanitizeTheme(parsedTheme, "theme", log, {
      widgetInstanceMap: sanitizer.widgetInstanceOverrideMap,
    });
    ensureNonEmptyTheme(sanitizedTheme, "theme");
    sanitizedProfile = bindEmbeddedTheme(sanitizedProfile, normalizedProfile.themeRef?.themeId);
  }

  const descriptors = buildExportAccountDescriptors(sanitizer);
  const displayName = resolveExportName(
    options.name,
    typeof sanitizedProfile.name === "string" ? sanitizedProfile.name : undefined,
    "Burn Profile",
    log,
  );
  const envelope = buildEnvelope({
    kind: "profile",
    name: displayName,
    accounts: descriptors,
    theme: sanitizedTheme,
    profile: sanitizedProfile,
  });
  const doc: BurnPortableDocument = {
    version: BURN_FILE_FORMAT.currentVersion,
    kind: "profile",
    name: displayName,
    accounts: descriptors,
    ...(sanitizedTheme ? { theme: sanitizedTheme } : {}),
    profile: sanitizedProfile,
    canonicalJSON: envelope,
  };
  return finalizeExport(
    doc,
    log.issues,
    Object.fromEntries(sanitizer.accountPlaceholders.entries()),
    { ...sanitizer.widgetIdMap },
  );
}

export function exportTileStyleBurnFile(options: {
  surfaceToken?: string;
  appearance?: LayoutThemeAppearance;
  layer?: string | Uint8Array | BurnJsonValue;
  name?: string;
}): BurnExportResult {
  const rawObj: BurnJsonObject = {};
  if (options.surfaceToken !== undefined) rawObj.surfaceToken = options.surfaceToken;
  if (options.appearance !== undefined) rawObj.appearance = options.appearance;
  if (options.layer !== undefined) {
    rawObj.layer =
      typeof options.layer === "string" || options.layer instanceof Uint8Array
        ? parseBurnJson(options.layer, BURN_FILE_FORMAT.maxBytes, BURN_FILE_FORMAT.maxDepth)
        : options.layer;
  }

  const log = new BurnIssueLog();
  const sanitized = sanitizeTileStyle(rawObj, "tileStyle", log);
  const payload = decodeTileStylePayload(sanitized);
  const displayName = resolveExportName(options.name, undefined, "Tile Style", log);
  const envelope = buildEnvelope({
    kind: "tileStyle",
    name: displayName,
    accounts: [],
    tileStyle: sanitized,
  });
  const doc: BurnPortableDocument = {
    version: BURN_FILE_FORMAT.currentVersion,
    kind: "tileStyle",
    name: displayName,
    accounts: [],
    tileStyle: payload,
    canonicalJSON: envelope,
  };
  return finalizeExport(doc, log.issues, {}, {});
}

// MARK: - Inspect & Probe API

export function inspectBurnFile(input: string | Uint8Array): BurnDecodedImport {
  const root = parseBurnJson(input, BURN_FILE_FORMAT.maxBytes, BURN_FILE_FORMAT.maxDepth);
  if (!isBurnJsonObject(root) || root.format !== BURN_FILE_FORMAT.formatName) {
    throw new BurnFileError("notBurnFile", "format", "Not a Burn portable file.");
  }
  if (
    typeof root.version !== "number" ||
    !Number.isFinite(root.version) ||
    Math.round(root.version) !== root.version ||
    Math.abs(root.version) >= 1e9
  ) {
    throw new BurnFileError("invalidEnvelope", "version", "Missing or invalid file version.");
  }
  const version = Math.trunc(root.version);
  if (version !== BURN_FILE_FORMAT.currentVersion) {
    throw new BurnFileError(
      "unsupportedVersion",
      "version",
      `Unsupported .burn file version ${version}. Update Burn to open this file.`,
    );
  }
  if (typeof root.kind !== "string" || !isBurnFileKind(root.kind)) {
    throw new BurnFileError("invalidEnvelope", "kind", "Unknown .burn file kind.");
  }
  const kind = root.kind;
  const payloadKey = payloadKeyForKind(kind);

  const allowedKeys = new Set<string>(["format", "version", "kind", "name", payloadKey]);
  if (kind === "profile") allowedKeys.add("theme");
  if (kind === "layout" || kind === "profile") allowedKeys.add("accounts");

  const log = new BurnIssueLog();
  for (const key of sortedKeys(root)) {
    if (!allowedKeys.has(key)) log.add("droppedKey", key);
  }

  const payloadValue = root[payloadKey];
  if (payloadValue === undefined) {
    throw new BurnFileError("invalidPayload", payloadKey, `Missing ${payloadKey} payload.`);
  }

  let sanitizedTheme: BurnJsonObject | undefined;
  let sanitizedLayout: BurnJsonObject | undefined;
  let sanitizedProfile: BurnJsonObject | undefined;
  let sanitizedTileStyleJSON: BurnJsonObject | undefined;
  let tileStylePayload: BurnTileStylePayload | undefined;
  let accountDescriptors: BurnAccountDescriptor[] = [];

  if (kind === "theme") {
    sanitizedTheme = sanitizeTheme(payloadValue, "theme", log);
    ensureNonEmptyTheme(sanitizedTheme, "theme");
  } else if (kind === "layout") {
    const sanitizer = new BurnLayoutSanitizer("import", false);
    sanitizedLayout = sanitizer.sanitizeLayout(payloadValue, "layout");
    for (const issue of sanitizer.issues) log.add(issue.code, issue.path);
    accountDescriptors = sanitizeImportedAccounts(
      root.accounts,
      sanitizer.accountSlots,
      sanitizer.accountWidgetCounts,
      log,
    );
  } else if (kind === "profile") {
    let hasEmbeddedTheme = false;
    if (root.theme !== undefined) {
      sanitizedTheme = sanitizeTheme(root.theme, "theme", log);
      ensureNonEmptyTheme(sanitizedTheme, "theme");
      hasEmbeddedTheme = true;
    }
    const sanitizer = new BurnLayoutSanitizer("import", hasEmbeddedTheme);
    sanitizedProfile = sanitizer.sanitizeProfile(payloadValue, "profile");
    for (const issue of sanitizer.issues) log.add(issue.code, issue.path);
    accountDescriptors = sanitizeImportedAccounts(
      root.accounts,
      sanitizer.accountSlots,
      sanitizer.accountWidgetCounts,
      log,
    );
  } else {
    sanitizedTileStyleJSON = sanitizeTileStyle(payloadValue, "tileStyle", log);
    tileStylePayload = decodeTileStylePayload(sanitizedTileStyleJSON);
  }

  const defaultName =
    kind === "theme"
      ? typeof sanitizedTheme?.name === "string"
        ? sanitizedTheme.name
        : "Imported Theme"
      : kind === "layout"
        ? "Imported Layout"
        : kind === "profile"
          ? typeof sanitizedProfile?.name === "string"
            ? sanitizedProfile.name
            : "Imported Profile"
          : "Imported Tile Style";

  let name: string;
  if (root.name !== undefined) {
    if (typeof root.name === "string" && isShareableLabel(root.name)) {
      name = root.name;
    } else {
      log.add("replacedName", "name");
      name = defaultName;
    }
  } else {
    name = defaultName;
  }

  const envelope = buildEnvelope({
    kind,
    name,
    accounts: accountDescriptors,
    theme: sanitizedTheme,
    layout: sanitizedLayout,
    profile: sanitizedProfile,
    tileStyle: sanitizedTileStyleJSON,
  });

  const doc: BurnPortableDocument = {
    version,
    kind,
    name,
    accounts: accountDescriptors,
    ...(sanitizedTheme ? { theme: sanitizedTheme } : {}),
    ...(sanitizedLayout ? { layout: sanitizedLayout } : {}),
    ...(sanitizedProfile ? { profile: sanitizedProfile } : {}),
    ...(tileStylePayload ? { tileStyle: tileStylePayload } : {}),
    canonicalJSON: envelope,
  };
  return { document: doc, preview: buildPreview(doc, [...log.issues]) };
}

export function probeBurnFileVersion(input: string | Uint8Array): BurnFileVersionProbe {
  try {
    const root = parseBurnJson(input, BURN_FILE_FORMAT.maxBytes, BURN_FILE_FORMAT.maxDepth);
    if (!isBurnJsonObject(root) || root.format !== BURN_FILE_FORMAT.formatName) {
      return {
        status: "invalid",
        error: new BurnFileError("notBurnFile", "format", "Not a Burn portable file."),
      };
    }
    if (
      typeof root.version !== "number" ||
      !Number.isFinite(root.version) ||
      Math.round(root.version) !== root.version ||
      Math.abs(root.version) >= 1e9
    ) {
      return {
        status: "invalid",
        error: new BurnFileError("invalidEnvelope", "version", "Missing or invalid file version."),
      };
    }
    const version = Math.trunc(root.version);
    if (version > BURN_FILE_FORMAT.currentVersion) {
      return { status: "newerVersion", version };
    }
    if (version < BURN_FILE_FORMAT.currentVersion) {
      return { status: "unsupportedVersion", version };
    }
    if (typeof root.kind !== "string" || !isBurnFileKind(root.kind)) {
      return {
        status: "invalid",
        error: new BurnFileError("invalidEnvelope", "kind", "Unknown .burn file kind."),
      };
    }
    return { status: "supported", version, kind: root.kind };
  } catch (err) {
    if (err instanceof BurnFileError) {
      return { status: "invalid", error: err };
    }
    return {
      status: "invalid",
      error: new BurnFileError("invalidJSON", "", "Not valid JSON."),
    };
  }
}

/**
 * Guard for host write adapters before saving over an existing file path.
 * Refuses to overwrite existing files when `allowOverwrite` is false, and ALWAYS refuses to
 * overwrite a `.burn` file from a newer Burn version.
 */
export function assertSafeWriteTarget(
  existingContent: string | Uint8Array | null,
  options: { allowOverwrite?: boolean } = {},
): { canWriteInPlace: boolean; reason?: string } {
  if (existingContent === null) return { canWriteInPlace: true };
  const probe = probeBurnFileVersion(existingContent);
  if (probe.status === "newerVersion") {
    throw new BurnFileError(
      "unsupportedVersion",
      "version",
      `Refusing to overwrite .burn file from newer Burn version ${probe.version}.`,
    );
  }
  if (!options.allowOverwrite) {
    return { canWriteInPlace: false, reason: "Existing file must not be overwritten; pick a sibling name." };
  }
  return { canWriteInPlace: true };
}

/** Computes a non-colliding sibling filename (e.g. `studio-2.burn`) given existing filenames in a folder. */
export function nonCollidingFileName(
  desiredName: string,
  existingNames: ReadonlySet<string>,
): string {
  const lowerExisting = new Set<string>([...existingNames].map((n) => n.toLowerCase()));
  if (!lowerExisting.has(desiredName.toLowerCase())) return desiredName;
  const dot = desiredName.lastIndexOf(".");
  const stem = dot > 0 ? desiredName.slice(0, dot) : desiredName;
  const ext = dot > 0 ? desiredName.slice(dot) : "";
  let suffix = 2;
  while (lowerExisting.has(`${stem}-${suffix}${ext}`.toLowerCase())) {
    suffix += 1;
  }
  return `${stem}-${suffix}${ext}`;
}

// MARK: - Explicit Account Remapping & Materialization API

function lookupMappedLocalId(
  mapping: BurnAccountMapping,
  slot: BurnAccountSlot,
): string | undefined {
  const table = slot.kind === "account" ? mapping.accounts : mapping.accountGroups;
  if (!Object.prototype.hasOwnProperty.call(table, slot.id)) return undefined;
  const value = table[slot.id];
  return typeof value === "string" && value.length > 0 ? value : undefined;
}

export function validateBurnAccountMapping(
  decoded: BurnDecodedImport,
  mapping: BurnAccountMapping,
  availableLocalAccounts?: readonly BurnLocalAccount[],
): void {
  const availableSet = availableLocalAccounts
    ? new Set(availableLocalAccounts.map((a) => accountSlotKey({ kind: a.kind, id: a.id })))
    : null;

  for (const descriptor of decoded.preview.requiredAccountMappings) {
    const localId = lookupMappedLocalId(mapping, { kind: descriptor.kind, id: descriptor.id });
    if (localId === undefined) {
      throw new BurnFileError(
        "unmappedAccount",
        `accounts.${descriptor.id}`,
        `Select a local ${descriptor.kind === "account" ? "account" : "account group"} for ${descriptor.id}.`,
      );
    }
    if (
      availableSet !== null &&
      !availableSet.has(accountSlotKey({ kind: descriptor.kind, id: localId }))
    ) {
      throw new BurnFileError(
        "unknownLocalAccount",
        `accounts.${descriptor.id}`,
        `Local ${descriptor.kind === "account" ? "account" : "account group"} '${localId}' was not found.`,
      );
    }
  }
}

export function materializeThemeImport(
  decoded: BurnDecodedImport,
  options: { existingThemeIds?: ReadonlySet<string>; preferredThemeId?: string } = {},
): BurnThemeImportPlan {
  if (decoded.document.kind !== "theme" || !decoded.document.theme) {
    throw new BurnFileError("invalidPayload", "theme", "Expected a theme .burn file.");
  }
  return makeThemePlan(
    decoded.document.theme,
    decoded.document.name,
    options.existingThemeIds ?? new Set(),
    options.preferredThemeId,
  );
}

export function materializeLayoutImport(
  decoded: BurnDecodedImport,
  options: {
    existingDocument?: LayoutDocument;
    strategy?: BurnLayoutImportStrategy;
    accountMapping?: BurnAccountMapping;
    availableLocalAccounts?: readonly BurnLocalAccount[];
    localShelfPolicy?: Pick<ShelfSemantics, "retentionDays" | "captureEnabled">;
    documentId?: string;
  } = {},
): BurnLayoutImportPlan {
  if (decoded.document.kind !== "layout" || !decoded.document.layout) {
    throw new BurnFileError("invalidPayload", "layout", "Expected a layout .burn file.");
  }
  const mapping = options.accountMapping ?? EMPTY_BURN_ACCOUNT_MAPPING;
  validateBurnAccountMapping(decoded, mapping, options.availableLocalAccounts);

  const localShelf = options.localShelfPolicy ?? existingShelfDeviceSettings(options.existingDocument);
  const remapped = applyRemappingAndLocalShelf(
    decoded.document.layout,
    mapping,
    undefined,
    localShelf,
  );
  const activeProfileId = typeof remapped.activeProfileId === "string" ? remapped.activeProfileId : "";
  const importedProfiles = structuredClone(remapped.profiles) as unknown as LayoutProfile[];
  const strategy = options.strategy ?? "replaceDocument";

  if (strategy === "replaceDocument" || !options.existingDocument) {
    const nextDoc = normalizeLayoutDocument({
      schemaVersion: LAYOUT_SCHEMA_VERSION,
      documentId: options.documentId ?? options.existingDocument?.documentId ?? "layout-imported",
      activeProfileId,
      profiles: importedProfiles,
    });
    return {
      document: nextDoc,
      importedProfileIds: nextDoc.profiles.map((p) => p.id),
    };
  }

  const base = structuredClone(options.existingDocument);
  const usedIds = new Set(base.profiles.map((p) => p.id));
  const addedIds: string[] = [];
  for (const profile of importedProfiles) {
    const uniqueId = nextStableId(profile.id, usedIds);
    usedIds.add(uniqueId);
    base.profiles.push({ ...profile, id: uniqueId });
    addedIds.push(uniqueId);
  }
  return {
    document: normalizeLayoutDocument(base),
    importedProfileIds: addedIds,
  };
}

export function materializeProfileImport(
  decoded: BurnDecodedImport,
  existingDocument: LayoutDocument,
  options: {
    existingThemeIds?: ReadonlySet<string>;
    preferredThemeId?: string;
    accountMapping?: BurnAccountMapping;
    availableLocalAccounts?: readonly BurnLocalAccount[];
    localShelfPolicy?: Pick<ShelfSemantics, "retentionDays" | "captureEnabled">;
    activate?: boolean;
  } = {},
): BurnProfileImportPlan {
  if (decoded.document.kind !== "profile" || !decoded.document.profile) {
    throw new BurnFileError("invalidPayload", "profile", "Expected a profile .burn file.");
  }
  const mapping = options.accountMapping ?? EMPTY_BURN_ACCOUNT_MAPPING;
  validateBurnAccountMapping(decoded, mapping, options.availableLocalAccounts);

  const embeddedThemeId = decoded.document.theme
    ? makeThemePlan(
        decoded.document.theme,
        decoded.document.name,
        options.existingThemeIds ?? new Set(),
        options.preferredThemeId,
      ).suggestedThemeId
    : undefined;

  const localShelf = options.localShelfPolicy ?? existingShelfDeviceSettings(existingDocument);
  const remappedProfile = applyRemappingAndLocalShelf(
    decoded.document.profile,
    mapping,
    embeddedThemeId,
    localShelf,
  );
  const profile = structuredClone(remappedProfile) as unknown as LayoutProfile;

  const nextDoc = structuredClone(existingDocument);
  const existingIds = new Set(nextDoc.profiles.map((p) => p.id));
  const uniqueProfileId = nextStableId(profile.id, existingIds);
  profile.id = uniqueProfileId;
  nextDoc.profiles.push(profile);
  if (options.activate !== false) {
    nextDoc.activeProfileId = uniqueProfileId;
  }
  const normalized = normalizeLayoutDocument(nextDoc);
  // Normalization preserves screen and widget order while making widget IDs unique across profiles.
  const finalProfile = normalized.profiles[normalized.profiles.length - 1];
  const screenIds = new Map<string, string>();
  const widgetIds = new Map<string, string>();
  for (let s = 0; s < profile.screens.length && s < finalProfile.screens.length; s++) {
    const origScreen = profile.screens[s];
    const finalScreen = finalProfile.screens[s];
    screenIds.set(origScreen.id, finalScreen.id);
    for (let w = 0; w < origScreen.widgets.length && w < finalScreen.widgets.length; w++) {
      widgetIds.set(origScreen.widgets[w].id, finalScreen.widgets[w].id);
    }
  }
  const embeddedTheme =
    decoded.document.theme && embeddedThemeId
      ? (() => {
          const remappedTheme = remapThemeScopes(decoded.document.theme, screenIds, widgetIds);
          const themeText = encodeBurnJson(remappedTheme);
          return {
            suggestedThemeId: embeddedThemeId,
            themeJSON: remappedTheme,
            themeText,
            themeBytes: encodeBurnJsonBytes(remappedTheme),
          };
        })()
      : undefined;
  return {
    document: normalized,
    importedProfileId: finalProfile.id,
    ...(embeddedTheme ? { embeddedTheme } : {}),
  };
}

export function materializeTileStyleImport(
  decoded: BurnDecodedImport,
  target: { profileId: string; screenId: string; widgetId: string },
  existingDocument: LayoutDocument,
): BurnTileStyleImportPlan {
  if (decoded.document.kind !== "tileStyle" || !decoded.document.tileStyle) {
    throw new BurnFileError("invalidPayload", "tileStyle", "Expected a tileStyle .burn file.");
  }
  const payload = decoded.document.tileStyle;
  const nextDoc = structuredClone(existingDocument);
  const profile = nextDoc.profiles.find((p) => p.id === target.profileId);
  if (!profile) throw new LayoutError("profileNotFound", `Layout profile not found: ${target.profileId}.`);
  const screen = profile.screens.find((s) => s.id === target.screenId);
  if (!screen) throw new LayoutError("screenNotFound", `Layout screen not found: ${target.screenId}.`);
  const widget = screen.widgets.find((w) => w.id === target.widgetId);
  if (!widget) throw new LayoutError("widgetNotFound", `Layout widget not found: ${target.widgetId}.`);

  if (payload.surfaceToken !== undefined || payload.appearance !== undefined) {
    const nextRef = { ...(widget.themeRef ?? {}) };
    if (payload.surfaceToken !== undefined) {
      nextRef.surfaceToken = payload.surfaceToken;
      widget.options = { ...(widget.options ?? {}), customSurfaceToken: true };
    }
    if (payload.appearance !== undefined) nextRef.appearance = payload.appearance;
    widget.themeRef = nextRef;
  }

  return {
    document: normalizeLayoutDocument(nextDoc),
    targetWidgetId: target.widgetId,
    ...(payload.layer ? { widgetInstanceOverride: structuredClone(payload.layer) } : {}),
  };
}

// MARK: - Internal helpers

function ensureNonEmptyTheme(theme: BurnJsonObject, path: string): void {
  const hasStyle = Object.keys(theme).some((k) => k !== "name");
  if (!hasStyle) {
    throw new BurnFileError("emptyPayload", path, "Theme has no usable styling.");
  }
}

function resolveExportName(
  explicit: string | undefined,
  fallbackCandidate: string | undefined,
  defaultName: string,
  log: BurnIssueLog,
): string {
  if (explicit !== undefined) {
    if (isShareableLabel(explicit)) return explicit;
    log.add("replacedName", "name");
  }
  if (fallbackCandidate !== undefined && isShareableLabel(fallbackCandidate)) {
    return fallbackCandidate;
  }
  return defaultName;
}

function buildExportAccountDescriptors(sanitizer: BurnLayoutSanitizer): BurnAccountDescriptor[] {
  return sanitizer.accountSlots.map((slot) => {
    const key = accountSlotKey(slot);
    const provider = sanitizer.accountProviders.get(key);
    return {
      id: slot.id,
      kind: slot.kind,
      ...(provider !== undefined ? { provider } : {}),
      widgetCount: sanitizer.accountWidgetCounts.get(key) ?? 0,
    };
  });
}

function sanitizeImportedAccounts(
  value: BurnJsonValue | undefined,
  usedSlots: readonly BurnAccountSlot[],
  widgetCounts: ReadonlyMap<string, number>,
  log: BurnIssueLog,
): BurnAccountDescriptor[] {
  const declaredProviders = new Map<string, string>();
  if (value !== undefined) {
    if (!isBurnJsonArray(value)) {
      log.add("invalidValue", "accounts");
      return usedSlots.map((slot) => ({
        id: slot.id,
        kind: slot.kind,
        widgetCount: widgetCounts.get(accountSlotKey(slot)) ?? 0,
      }));
    }
    if (value.length > BURN_FILE_FORMAT.maxAccounts) {
      throw new BurnFileError(
        "limitExceeded",
        "accounts",
        `More than ${BURN_FILE_FORMAT.maxAccounts} accounts.`,
      );
    }
    const usedSet = new Set(usedSlots.map(accountSlotKey));
    for (let i = 0; i < value.length; i++) {
      const itemPath = burnPath("accounts", i);
      const item = value[i];
      if (
        !isBurnJsonObject(item) ||
        typeof item.id !== "string" ||
        !isSafeId(item.id) ||
        (item.kind !== "account" && item.kind !== "accountGroup")
      ) {
        log.add("invalidValue", itemPath);
        continue;
      }
      for (const key of sortedKeys(item)) {
        if (key !== "id" && key !== "kind" && key !== "provider") {
          log.add("droppedKey", burnPath(itemPath, key));
        }
      }
      const slotKey = accountSlotKey({ kind: item.kind, id: item.id });
      if (!usedSet.has(slotKey)) {
        log.add("unusedAccount", itemPath);
        continue;
      }
      if (item.provider !== undefined) {
        if (
          item.kind === "account" &&
          typeof item.provider === "string" &&
          KNOWN_PROVIDERS.has(item.provider)
        ) {
          declaredProviders.set(slotKey, item.provider);
        } else {
          log.add("invalidValue", burnPath(itemPath, "provider"));
        }
      }
    }
  }
  return usedSlots.map((slot) => {
    const key = accountSlotKey(slot);
    const provider = declaredProviders.get(key);
    return {
      id: slot.id,
      kind: slot.kind,
      ...(provider !== undefined ? { provider } : {}),
      widgetCount: widgetCounts.get(key) ?? 0,
    };
  });
}

function bindEmbeddedTheme(
  profile: BurnJsonObject,
  originalProfileThemeId: string | undefined,
): BurnJsonObject {
  const next: BurnJsonObject = { ...profile };
  const ref: BurnJsonObject = isBurnJsonObject(next.themeRef) ? { ...next.themeRef } : {};
  ref.themeId = BURN_FILE_FORMAT.embeddedThemeId;
  next.themeRef = ref;

  if (originalProfileThemeId && isBurnJsonArray(next.screens)) {
    next.screens = next.screens.map((screen) =>
      rewriteThemeId(screen, originalProfileThemeId, BURN_FILE_FORMAT.embeddedThemeId),
    );
  }
  return next;
}

function rewriteThemeId(node: BurnJsonValue, oldId: string, newId: string): BurnJsonValue {
  if (!isBurnJsonObject(node)) return node;
  const next: BurnJsonObject = { ...node };
  if (isBurnJsonObject(next.themeRef) && next.themeRef.themeId === oldId) {
    next.themeRef = { ...next.themeRef, themeId: newId };
  }
  for (const key of ["screens", "widgets", "groups"]) {
    const list = next[key];
    if (isBurnJsonArray(list)) {
      next[key] = list.map((item) => rewriteThemeId(item, oldId, newId));
    }
  }
  return next;
}

function decodeTileStylePayload(value: BurnJsonObject): BurnTileStylePayload {
  const out: BurnTileStylePayload = {};
  if (typeof value.surfaceToken === "string") out.surfaceToken = value.surfaceToken;
  if (
    value.appearance === "system" ||
    value.appearance === "light" ||
    value.appearance === "dark"
  ) {
    out.appearance = value.appearance;
  }
  if (isBurnJsonObject(value.layer)) out.layer = value.layer;
  return out;
}

function buildEnvelope(parts: {
  kind: BurnFileKind;
  name: string;
  accounts: readonly BurnAccountDescriptor[];
  theme?: BurnJsonObject;
  layout?: BurnJsonObject;
  profile?: BurnJsonObject;
  tileStyle?: BurnJsonObject;
}): BurnJsonObject {
  const obj: BurnJsonObject = {
    format: BURN_FILE_FORMAT.formatName,
    version: BURN_FILE_FORMAT.currentVersion,
    kind: parts.kind,
    name: parts.name,
  };
  if (parts.accounts.length > 0) {
    obj.accounts = parts.accounts.map((d) => {
      const entry: BurnJsonObject = { id: d.id, kind: d.kind };
      if (d.provider !== undefined) entry.provider = d.provider;
      return entry;
    });
  }
  if (parts.theme !== undefined) obj.theme = parts.theme;
  if (parts.layout !== undefined) obj.layout = parts.layout;
  if (parts.profile !== undefined) obj.profile = parts.profile;
  if (parts.tileStyle !== undefined) obj.tileStyle = parts.tileStyle;
  return obj;
}

function finalizeExport(
  document: BurnPortableDocument,
  issues: readonly BurnFileIssue[],
  accountPlaceholders: Record<string, string>,
  widgetIdMap: Record<string, string>,
): BurnExportResult {
  const text = encodeBurnJson(document.canonicalJSON);
  const bytes = encodeBurnJsonBytes(document.canonicalJSON);
  if (bytes.byteLength > BURN_FILE_FORMAT.maxBytes) {
    throw new BurnFileError(
      "tooLarge",
      "",
      `Exported .burn file exceeds ${BURN_FILE_FORMAT.maxBytes} bytes.`,
    );
  }
  return {
    document,
    text,
    bytes,
    issues: [...issues],
    accountPlaceholders,
    widgetIdMap,
  };
}

function buildPreview(
  document: BurnPortableDocument,
  issues: BurnFileIssue[],
): BurnImportPreview {
  let profiles: BurnJsonObject[] = [];
  if (document.layout && isBurnJsonArray(document.layout.profiles)) {
    profiles = document.layout.profiles.filter(isBurnJsonObject);
  } else if (document.profile) {
    profiles = [document.profile];
  }

  let screenCount = 0;
  let widgetCount = 0;
  let groupCount = 0;
  for (const profile of profiles) {
    const screens = isBurnJsonArray(profile.screens) ? profile.screens.filter(isBurnJsonObject) : [];
    screenCount += screens.length;
    for (const screen of screens) {
      if (isBurnJsonArray(screen.widgets)) widgetCount += screen.widgets.length;
      if (isBurnJsonArray(screen.groups)) groupCount += screen.groups.length;
    }
  }

  const themeSections = document.theme
    ? Object.keys(document.theme)
        .filter((k) => k !== "name")
        .sort(compareUtf16)
    : [];

  const tileStyleSummary: BurnTileStyleSummary | undefined = document.tileStyle
    ? {
        ...(document.tileStyle.surfaceToken !== undefined
          ? { surfaceToken: document.tileStyle.surfaceToken }
          : {}),
        ...(document.tileStyle.appearance !== undefined
          ? { appearance: document.tileStyle.appearance }
          : {}),
        hasLayer: document.tileStyle.layer !== undefined,
        layerSections: document.tileStyle.layer
          ? Object.keys(document.tileStyle.layer).sort(compareUtf16)
          : [],
      }
    : undefined;

  return {
    kind: document.kind,
    version: document.version,
    name: document.name,
    includesEmbeddedTheme: document.kind === "profile" && document.theme !== undefined,
    profileCount: profiles.length,
    screenCount,
    widgetCount,
    groupCount,
    themeSections,
    ...(tileStyleSummary ? { tileStyleSummary } : {}),
    requiredAccountMappings: document.accounts,
    requiresAccountMapping: document.accounts.length > 0,
    issues,
  };
}

function remapThemeScopes(
  theme: BurnJsonObject,
  screenIds: ReadonlyMap<string, string>,
  widgetIds: ReadonlyMap<string, string>,
): BurnJsonObject {
  if (!isBurnJsonObject(theme.overrides)) return theme;
  const overrides: BurnJsonObject = { ...theme.overrides };
  for (const [scope, ids] of [
    ["screens", screenIds],
    ["widget-instances", widgetIds],
  ] as const) {
    const entries = overrides[scope];
    if (!isBurnJsonObject(entries)) continue;
    const targetIds = new Set(ids.values());
    const remapped: BurnJsonObject = {};
    for (const [key, value] of Object.entries(entries)) {
      if (!ids.has(key) && !targetIds.has(key)) {
        remapped[key] = value;
      }
    }
    for (const [oldId, newId] of ids.entries()) {
      if (Object.prototype.hasOwnProperty.call(entries, oldId)) {
        remapped[newId] = entries[oldId];
      }
    }
    overrides[scope] = remapped;
  }
  return { ...theme, overrides };
}

function makeThemePlan(
  themeJSON: BurnJsonObject,
  fallbackName: string,
  existingThemeIds: ReadonlySet<string>,
  preferredThemeId: string | undefined,
): BurnThemeImportPlan {
  const seed =
    preferredThemeId ?? (typeof themeJSON.name === "string" ? themeJSON.name : fallbackName);
  const suggestedThemeId = slugifyThemeId(seed, existingThemeIds);
  const themeText = encodeBurnJson(themeJSON);
  return {
    suggestedThemeId,
    themeJSON,
    themeText,
    themeBytes: encodeBurnJsonBytes(themeJSON),
  };
}

function existingShelfDeviceSettings(
  document: LayoutDocument | undefined,
): { retentionDays: number; captureEnabled: boolean } {
  const active = document?.profiles.find((profile) => profile.id === document.activeProfileId)
    ?? document?.profiles[0];
  return active?.screens.find((screen) => screen.kind === "shelf")?.shelf ?? DEFAULT_SHELF_SEMANTICS;
}

function applyRemappingAndLocalShelf(
  node: BurnJsonObject,
  mapping: BurnAccountMapping,
  embeddedThemeId: string | undefined,
  localShelf: { retentionDays: number; captureEnabled: boolean },
): BurnJsonObject {
  const obj: BurnJsonObject = { ...node };

  if (isBurnJsonArray(obj.profiles)) {
    obj.profiles = obj.profiles.map((p) =>
      isBurnJsonObject(p)
        ? applyRemappingAndLocalShelf(p, mapping, embeddedThemeId, localShelf)
        : p,
    );
    return obj;
  }

  if (
    embeddedThemeId !== undefined &&
    isBurnJsonObject(obj.themeRef) &&
    obj.themeRef.themeId === BURN_FILE_FORMAT.embeddedThemeId
  ) {
    obj.themeRef = { ...obj.themeRef, themeId: embeddedThemeId };
  }

  if (isBurnJsonArray(obj.screens)) {
    obj.screens = obj.screens.map((s) =>
      isBurnJsonObject(s)
        ? applyRemappingAndLocalShelf(s, mapping, embeddedThemeId, localShelf)
        : s,
    );
  }

  if (obj.kind === "shelf") {
    obj.shelf = {
      ...(isBurnJsonObject(obj.shelf) ? obj.shelf : DEFAULT_SHELF_SEMANTICS),
      retentionDays: localShelf.retentionDays,
      captureEnabled: localShelf.captureEnabled,
    };
  }

  if (isBurnJsonArray(obj.groups)) {
    obj.groups = obj.groups.map((g) =>
      isBurnJsonObject(g)
        ? applyRemappingAndLocalShelf(g, mapping, embeddedThemeId, localShelf)
        : g,
    );
  }

  if (isBurnJsonArray(obj.widgets)) {
    obj.widgets = obj.widgets.map((w) => {
      if (!isBurnJsonObject(w)) return w;
      const widgetObj: BurnJsonObject = { ...w };
      if (
        embeddedThemeId !== undefined &&
        isBurnJsonObject(widgetObj.themeRef) &&
        widgetObj.themeRef.themeId === BURN_FILE_FORMAT.embeddedThemeId
      ) {
        widgetObj.themeRef = { ...widgetObj.themeRef, themeId: embeddedThemeId };
      }
      if (
        isBurnJsonObject(widgetObj.source) &&
        typeof widgetObj.source.domain === "string" &&
        typeof widgetObj.source.targetId === "string"
      ) {
        const source: BurnJsonObject = { ...widgetObj.source };
        if (source.domain === "account") {
          const mapped = lookupMappedLocalId(mapping, {
            kind: "account",
            id: source.targetId as string,
          });
          if (mapped !== undefined) source.targetId = mapped;
          if (typeof source.qualifier === "string") {
            const mappedGroup = lookupMappedLocalId(mapping, {
              kind: "accountGroup",
              id: source.qualifier,
            });
            if (mappedGroup !== undefined) source.qualifier = mappedGroup;
          }
        } else if (source.domain === "accountGroup") {
          const mapped = lookupMappedLocalId(mapping, {
            kind: "accountGroup",
            id: source.targetId as string,
          });
          if (mapped !== undefined) source.targetId = mapped;
        }
        widgetObj.source = source;
        if (
          (source.domain === "account" || source.domain === "accountGroup") &&
          isBurnJsonObject(widgetObj.themeRef) &&
          typeof widgetObj.themeRef.surfaceToken === "string" &&
          widgetObj.themeRef.surfaceToken.length > 0
        ) {
          const nextOptions = isBurnJsonObject(widgetObj.options) ? { ...widgetObj.options } : {};
          if (nextOptions.customSurfaceToken !== false) {
            nextOptions.customSurfaceToken = true;
            widgetObj.options = nextOptions;
          }
        }
      }
      return widgetObj;
    });
  }

  return obj;
}
