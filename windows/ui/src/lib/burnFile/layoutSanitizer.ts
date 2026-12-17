/**
 * Allowlisted layout/profile sanitizer for `.burn` files.
 * Mirrors `Sources/Burn/Portable/BurnLayoutSanitizer.swift` exactly.
 */

import {
  DEFAULT_SHELF_SEMANTICS,
  LAYOUT_GRID_COLUMNS,
  LAYOUT_SOURCE_DOMAINS,
  LAYOUT_WIDGET_KINDS,
} from "../layoutEngine";
import {
  BURN_FILE_FORMAT,
  BurnFileError,
  BurnIssueLog,
  KNOWN_PROVIDERS,
  SAFE_SETTINGS_SECTIONS,
  burnPath,
  isPersonalInstanceKey,
  isSafeIcon,
  isSafeId,
  isSafeScope,
  isShareableLabel,
  looksPersonal,
  nextNumberedId,
  sortedKeys,
  type BurnFileIssue,
} from "./format";
import {
  isBurnJsonArray,
  isBurnJsonObject,
  type BurnJsonObject,
  type BurnJsonValue,
} from "./json";
import { BURN_THEME_COLOR_TOKENS, BURN_THEME_PLATFORM_TOKENS } from "./themeSanitizer";

export type BurnAccountSlotKind = "account" | "accountGroup";

export interface BurnAccountSlot {
  kind: BurnAccountSlotKind;
  id: string;
}

export function accountSlotKey(slot: BurnAccountSlot): string {
  return `${slot.kind}:${slot.id}`;
}

const SCREEN_KINDS: ReadonlySet<string> = new Set(["grid", "shelf"]);
const BUILT_IN_ROLES: ReadonlySet<string> = new Set(["dashboard", "usage", "system", "shelf"]);
const PACKING_MODES: ReadonlySet<string> = new Set(["vertical", "none"]);
const ROW_UNITS: ReadonlySet<string> = new Set(["standard", "compact"]);
const APPEARANCES: ReadonlySet<string> = new Set(["system", "light", "dark"]);
const SOURCE_DOMAINS: ReadonlySet<string> = new Set<string>(LAYOUT_SOURCE_DOMAINS);
const WIDGET_KINDS: ReadonlySet<string> = new Set<string>(LAYOUT_WIDGET_KINDS);

const PROFILE_KEYS: ReadonlySet<string> = new Set([
  "id",
  "name",
  "activeScreenId",
  "themeRef",
  "screens",
]);
const SCREEN_KEYS: ReadonlySet<string> = new Set([
  "id",
  "name",
  "kind",
  "builtInRole",
  "icon",
  "themeRef",
  "grid",
  "widgets",
  "groups",
  "shelf",
]);
const WIDGET_KEYS: ReadonlySet<string> = new Set([
  "id",
  "kind",
  "title",
  "source",
  "frame",
  "constraints",
  "hidden",
  "locked",
  "themeRef",
  "options",
]);
const GROUP_KEYS: ReadonlySet<string> = new Set([
  "id",
  "name",
  "widgetIds",
  "collapsed",
  "themeRef",
]);

const BOOL_OPTION_KEYS: ReadonlySet<string> = new Set([
  "compactHeader",
  "hideTitle",
  "showProgress",
  "showReset",
  "showBadge",
  "showSparkline",
  "showHeader",
  "customSurfaceToken",
  "customTitle",
]);
const SAFE_ID_OPTION_KEYS: ReadonlySet<string> = new Set(["icon", "metric"]);
const LIST_OPTION_KEYS: ReadonlySet<string> = new Set(["hiddenWindows", "stats"]);
const CHOICE_OPTIONS: Readonly<Record<string, ReadonlySet<string>>> = {
  display: new Set(["automatic", "number", "bar", "ring", "chart", "compact"]),
  density: new Set(["comfortable", "compact", "minimal"]),
  legacySize: new Set(["s", "m", "l"]),
  orderMode: new Set(["manual", "closestToLimit"]),
};
const SIMPLE_MAC_CLICK_ACTIONS: ReadonlySet<string> = new Set(["refresh", "copy", "details"]);
const SIMPLE_WINDOWS_CLICK_ACTIONS: ReadonlySet<string> = new Set([
  "none",
  "refreshSource",
  "copySummary",
  "toggleExpanded",
]);

export type BurnLayoutSanitizerMode = "export" | "import";

export class BurnLayoutSanitizer {
  readonly mode: BurnLayoutSanitizerMode;
  readonly allowsEmbeddedTheme: boolean;
  readonly localAccountProviders: Readonly<Record<string, string>>;

  private readonly log = new BurnIssueLog();
  readonly accountSlots: BurnAccountSlot[] = [];
  private readonly accountSlotSet = new Set<string>();
  /** Export only: local slot key -> anonymous placeholder id. */
  readonly accountPlaceholders = new Map<string, string>();
  /** Export only: portable slot key -> allowlisted provider id. */
  readonly accountProviders = new Map<string, string>();
  /** Original widget id -> sanitized widget id written to the file. */
  readonly widgetIdMap: Record<string, string> = {};
  /** Export only: local widget ids and legacy instance keys -> sanitized anonymous widget id. */
  readonly widgetInstanceOverrideMap: Record<string, string> = {};
  /** Widget reference count per portable slot key. */
  readonly accountWidgetCounts = new Map<string, number>();

  private reservedIds = new Set<string>();
  private readonly assignedProfileIds = new Set<string>();
  private readonly assignedWidgetIds = new Set<string>();
  private readonly profileIdMap = new Map<string, string>();

  constructor(
    mode: BurnLayoutSanitizerMode,
    allowsEmbeddedTheme: boolean,
    localAccountProviders: Readonly<Record<string, string>> = {},
  ) {
    this.mode = mode;
    this.allowsEmbeddedTheme = allowsEmbeddedTheme;
    this.localAccountProviders = localAccountProviders;
  }

  get issues(): readonly BurnFileIssue[] {
    return this.log.issues;
  }

  sanitizeLayout(value: BurnJsonValue, path: string): BurnJsonObject {
    if (!isBurnJsonObject(value)) {
      throw new BurnFileError("invalidPayload", path, "Layout must be an object.");
    }
    for (const key of sortedKeys(value)) {
      if (key !== "activeProfileId" && key !== "profiles") {
        this.log.add("droppedKey", burnPath(path, key));
      }
    }
    const profiles = value.profiles;
    if (!isBurnJsonArray(profiles) || profiles.length === 0) {
      throw new BurnFileError(
        "invalidPayload",
        burnPath(path, "profiles"),
        "A layout needs at least one profile.",
      );
    }
    if (profiles.length > BURN_FILE_FORMAT.maxProfiles) {
      throw new BurnFileError(
        "limitExceeded",
        burnPath(path, "profiles"),
        `More than ${BURN_FILE_FORMAT.maxProfiles} profiles.`,
      );
    }
    this.reservedIds = collectIds(value);
    const out: BurnJsonObject[] = [];
    for (let i = 0; i < profiles.length; i++) {
      out.push(
        this.sanitizeProfileBody(profiles[i], i, burnPath(burnPath(path, "profiles"), i)),
      );
    }
    let active = out[0].id as string;
    if (typeof value.activeProfileId === "string") {
      const mapped = this.profileIdMap.get(value.activeProfileId);
      if (mapped !== undefined) active = mapped;
    }
    return { activeProfileId: active, profiles: out };
  }

  sanitizeProfile(value: BurnJsonValue, path: string): BurnJsonObject {
    this.reservedIds = collectIds(value);
    return this.sanitizeProfileBody(value, 0, path);
  }

  private sanitizeProfileBody(
    value: BurnJsonValue,
    index: number,
    path: string,
  ): BurnJsonObject {
    if (!isBurnJsonObject(value)) {
      throw new BurnFileError("invalidPayload", path, "Profile must be an object.");
    }
    for (const key of sortedKeys(value)) {
      if (!PROFILE_KEYS.has(key)) {
        this.log.add("droppedKey", burnPath(path, key));
      }
    }
    const out: BurnJsonObject = {};
    const originalId = typeof value.id === "string" ? value.id : undefined;
    const id = this.assignId(
      originalId,
      "profile",
      false,
      this.assignedProfileIds,
      burnPath(path, "id"),
    );
    if (originalId !== undefined && !this.profileIdMap.has(originalId)) {
      this.profileIdMap.set(originalId, id);
    }
    out.id = id;
    out.name = this.label(value.name, `Profile ${index + 1}`, burnPath(path, "name"));
    const themeRef = this.sanitizeThemeRef(value.themeRef, burnPath(path, "themeRef"));
    if (themeRef !== null) out.themeRef = themeRef;

    const screensPath = burnPath(path, "screens");
    const screens = value.screens;
    if (!isBurnJsonArray(screens) || screens.length === 0) {
      throw new BurnFileError("invalidPayload", screensPath, "A profile needs at least one screen.");
    }
    if (screens.length > BURN_FILE_FORMAT.maxScreensPerProfile) {
      throw new BurnFileError(
        "limitExceeded",
        screensPath,
        `More than ${BURN_FILE_FORMAT.maxScreensPerProfile} screens.`,
      );
    }

    const assignedScreenIds = new Set<string>();
    const screenIdMap = new Map<string, string>();
    const planned: {
      index: number;
      id: string;
      object: BurnJsonObject;
      kind: string;
    }[] = [];

    for (let i = 0; i < screens.length; i++) {
      const screenPath = burnPath(screensPath, i);
      const screen = screens[i];
      if (
        !isBurnJsonObject(screen) ||
        typeof screen.kind !== "string" ||
        !SCREEN_KINDS.has(screen.kind)
      ) {
        this.log.add("invalidValue", screenPath);
        continue;
      }
      const origScreenId = typeof screen.id === "string" ? screen.id : undefined;
      const screenId = this.assignId(
        origScreenId,
        "screen",
        false,
        assignedScreenIds,
        burnPath(screenPath, "id"),
      );
      if (origScreenId !== undefined && !screenIdMap.has(origScreenId)) {
        screenIdMap.set(origScreenId, screenId);
      }
      planned.push({ index: i, id: screenId, object: screen, kind: screen.kind });
    }

    if (planned.length === 0) {
      throw new BurnFileError("invalidPayload", screensPath, "No usable screen.");
    }

    const outScreens: BurnJsonObject[] = [];
    for (const item of planned) {
      outScreens.push(
        this.sanitizeScreenBody(
          item.object,
          item.id,
          item.kind,
          item.index,
          burnPath(screensPath, item.index),
          assignedScreenIds,
          screenIdMap,
        ),
      );
    }
    out.screens = outScreens;
    const firstScreen = outScreens[0].id as string;
    if (typeof value.activeScreenId === "string") {
      const mapped = screenIdMap.get(value.activeScreenId);
      out.activeScreenId = mapped ?? firstScreen;
    } else {
      out.activeScreenId = firstScreen;
    }
    return out;
  }

  private sanitizeScreenBody(
    object: BurnJsonObject,
    assignedId: string,
    kind: string,
    index: number,
    path: string,
    validScreenIds: ReadonlySet<string>,
    screenIdMap: ReadonlyMap<string, string>,
  ): BurnJsonObject {
    for (const key of sortedKeys(object)) {
      if (!SCREEN_KEYS.has(key)) {
        this.log.add("droppedKey", burnPath(path, key));
      }
    }
    const out: BurnJsonObject = { id: assignedId, kind };
    out.name = this.label(object.name, `Screen ${index + 1}`, burnPath(path, "name"));

    if (object.builtInRole !== undefined) {
      if (typeof object.builtInRole === "string" && BUILT_IN_ROLES.has(object.builtInRole)) {
        out.builtInRole = object.builtInRole;
      } else {
        this.log.add("invalidValue", burnPath(path, "builtInRole"));
      }
    }
    if (object.icon !== undefined) {
      if (typeof object.icon === "string" && isSafeIcon(object.icon)) {
        out.icon = object.icon;
      } else {
        this.log.add("invalidValue", burnPath(path, "icon"));
      }
    }
    const themeRef = this.sanitizeThemeRef(object.themeRef, burnPath(path, "themeRef"));
    if (themeRef !== null) out.themeRef = themeRef;

    out.grid = this.sanitizeGrid(object.grid, burnPath(path, "grid"));

    const widgetsPath = burnPath(path, "widgets");
    const widgets = isBurnJsonArray(object.widgets) ? object.widgets : [];
    if (widgets.length > BURN_FILE_FORMAT.maxWidgetsPerScreen) {
      throw new BurnFileError(
        "limitExceeded",
        widgetsPath,
        `More than ${BURN_FILE_FORMAT.maxWidgetsPerScreen} widgets.`,
      );
    }
    const screenWidgetMap = new Map<string, string>();
    const outWidgets: BurnJsonObject[] = [];
    for (let i = 0; i < widgets.length; i++) {
      const sanitized = this.sanitizeWidget(
        widgets[i],
        burnPath(widgetsPath, i),
        screenWidgetMap,
        validScreenIds,
        screenIdMap,
      );
      if (sanitized !== null) outWidgets.push(sanitized);
    }
    out.widgets = outWidgets;

    const groupsPath = burnPath(path, "groups");
    const groups = isBurnJsonArray(object.groups) ? object.groups : [];
    if (groups.length > BURN_FILE_FORMAT.maxGroupsPerScreen) {
      throw new BurnFileError(
        "limitExceeded",
        groupsPath,
        `More than ${BURN_FILE_FORMAT.maxGroupsPerScreen} groups.`,
      );
    }
    const groupIds = new Set<string>();
    const outGroups: BurnJsonObject[] = [];
    for (let i = 0; i < groups.length; i++) {
      const sanitized = this.sanitizeGroup(
        groups[i],
        i,
        burnPath(groupsPath, i),
        groupIds,
        screenWidgetMap,
      );
      if (sanitized !== null) outGroups.push(sanitized);
    }
    out.groups = outGroups;

    if (object.shelf !== undefined) {
      const shelf = this.sanitizeShelf(object.shelf, burnPath(path, "shelf"));
      if (shelf !== null) out.shelf = shelf;
    }
    return out;
  }

  private sanitizeGrid(value: BurnJsonValue | undefined, path: string): BurnJsonObject {
    const out: BurnJsonObject = {
      columns: LAYOUT_GRID_COLUMNS,
      packing: "vertical",
      rowUnit: "standard",
    };
    if (value === undefined) return out;
    if (!isBurnJsonObject(value)) {
      this.log.add("invalidValue", path);
      return out;
    }
    for (const key of sortedKeys(value)) {
      const child = value[key];
      const keyPath = burnPath(path, key);
      if (key === "columns") {
        const cols = this.integer(child, 1, LAYOUT_GRID_COLUMNS, keyPath);
        if (cols !== null) out.columns = cols;
      } else if (key === "packing") {
        if (typeof child === "string" && PACKING_MODES.has(child)) {
          out.packing = child;
        } else {
          this.log.add("invalidValue", keyPath);
        }
      } else if (key === "rowUnit") {
        if (typeof child === "string" && ROW_UNITS.has(child)) {
          out.rowUnit = child;
        } else {
          this.log.add("invalidValue", keyPath);
        }
      } else {
        this.log.add("droppedKey", keyPath);
      }
    }
    return out;
  }

  private sanitizeShelf(value: BurnJsonValue, path: string): BurnJsonObject | null {
    if (!isBurnJsonObject(value)) {
      this.log.add("invalidValue", path);
      return null;
    }
    const out: BurnJsonObject = {
      expanded: DEFAULT_SHELF_SEMANTICS.expanded,
      compactColumns: DEFAULT_SHELF_SEMANTICS.compactColumns,
      expandedColumns: DEFAULT_SHELF_SEMANTICS.expandedColumns,
      showFooterActions: DEFAULT_SHELF_SEMANTICS.showFooterActions,
    };
    for (const key of sortedKeys(value)) {
      const child = value[key];
      const keyPath = burnPath(path, key);
      if (key === "expanded" || key === "showFooterActions") {
        if (typeof child === "boolean") {
          out[key] = child;
        } else {
          this.log.add("invalidValue", keyPath);
        }
      } else if (key === "compactColumns" || key === "expandedColumns") {
        const cols = this.integer(child, 1, 8, keyPath);
        if (cols !== null) out[key] = cols;
      } else if (key === "retentionDays" || key === "captureEnabled") {
        this.log.add("deviceSettings", keyPath);
      } else {
        this.log.add("droppedKey", keyPath);
      }
    }
    return out;
  }

  private sanitizeWidget(
    value: BurnJsonValue,
    path: string,
    idMap: Map<string, string>,
    validScreenIds: ReadonlySet<string>,
    screenIdMap: ReadonlyMap<string, string>,
  ): BurnJsonObject | null {
    if (
      !isBurnJsonObject(value) ||
      typeof value.kind !== "string" ||
      !WIDGET_KINDS.has(value.kind) ||
      !isBurnJsonObject(value.source) ||
      typeof value.source.domain !== "string" ||
      !SOURCE_DOMAINS.has(value.source.domain) ||
      typeof value.source.targetId !== "string" ||
      value.source.targetId.length === 0
    ) {
      this.log.add("invalidValue", path);
      return null;
    }

    const domain = value.source.domain;
    const targetId = value.source.targetId;
    const accountKind: BurnAccountSlotKind | null =
      domain === "account" ? "account" : domain === "accountGroup" ? "accountGroup" : null;

    if (accountKind === null || this.mode === "import") {
      if (!isSafeId(targetId)) {
        this.log.add("invalidValue", path);
        return null;
      }
    }

    const frame = this.sanitizeFrame(value.frame, burnPath(path, "frame"));
    if (frame === null) {
      this.log.add("invalidValue", path);
      return null;
    }

    for (const key of sortedKeys(value)) {
      if (!WIDGET_KEYS.has(key)) {
        this.log.add("droppedKey", burnPath(path, key));
      }
    }

    const out: BurnJsonObject = { kind: value.kind, frame };
    const originalId = typeof value.id === "string" ? value.id : undefined;
    const forceAnonymousId =
      this.mode === "export" &&
      (accountKind !== null || (originalId !== undefined && isPersonalInstanceKey(originalId)));
    const idPrefix =
      accountKind === "account"
        ? "widget-account"
        : accountKind === "accountGroup"
          ? "widget-group"
          : "widget";
    const id = this.assignId(
      originalId,
      idPrefix,
      forceAnonymousId,
      this.assignedWidgetIds,
      burnPath(path, "id"),
    );
    if (originalId !== undefined) {
      if (!idMap.has(originalId)) idMap.set(originalId, id);
      if (!Object.prototype.hasOwnProperty.call(this.widgetIdMap, originalId)) {
        this.widgetIdMap[originalId] = id;
      }
      if (
        this.mode === "export" &&
        !Object.prototype.hasOwnProperty.call(this.widgetInstanceOverrideMap, originalId)
      ) {
        this.widgetInstanceOverrideMap[originalId] = id;
      }
    }
    out.id = id;

    if (value.title !== undefined) {
      if (accountKind === null && typeof value.title === "string" && isShareableLabel(value.title)) {
        out.title = value.title;
      } else {
        this.log.add("droppedTitle", burnPath(path, "title"));
      }
    }

    const sourcePath = burnPath(path, "source");
    const source: BurnJsonObject = { domain };
    if (accountKind !== null) {
      source.targetId = this.accountTarget(
        { kind: accountKind, id: targetId },
        burnPath(sourcePath, "targetId"),
      );
    } else {
      source.targetId = targetId;
    }

    let localMemberGroupId: string | null = null;
    for (const key of sortedKeys(value.source)) {
      if (key === "domain" || key === "targetId") continue;
      const keyPath = burnPath(sourcePath, key);
      const rawChild = value.source[key];
      if (key === "scope") {
        if (typeof rawChild === "string" && isSafeScope(rawChild)) {
          source.scope = rawChild;
        } else {
          this.log.add("invalidValue", keyPath);
        }
      } else if (key === "qualifier") {
        if (domain === "account") {
          if (typeof rawChild === "string" && rawChild.length > 0) {
            if (this.mode === "export") {
              localMemberGroupId = rawChild;
              source.qualifier = this.accountTarget(
                { kind: "accountGroup", id: rawChild },
                keyPath,
              );
            } else if (isSafeId(rawChild)) {
              source.qualifier = this.accountTarget(
                { kind: "accountGroup", id: rawChild },
                keyPath,
              );
            } else {
              this.log.add("invalidValue", keyPath);
            }
          } else {
            this.log.add("invalidValue", keyPath);
          }
        } else if (domain === "accountGroup") {
          this.log.add("anonymizedAccount", keyPath);
        } else if (typeof rawChild === "string" && isSafeId(rawChild)) {
          source.qualifier = rawChild;
        } else {
          this.log.add("invalidValue", keyPath);
        }
      } else {
        this.log.add("droppedKey", keyPath);
      }
    }
    out.source = source;

    if (this.mode === "export" && accountKind !== null) {
      if (accountKind === "account") {
        const legacyKey =
          localMemberGroupId !== null
            ? `member:${localMemberGroupId}:${targetId}`
            : `account:${targetId}`;
        if (!Object.prototype.hasOwnProperty.call(this.widgetInstanceOverrideMap, legacyKey)) {
          this.widgetInstanceOverrideMap[legacyKey] = id;
        }
      } else {
        const legacyKey = `group:${targetId}`;
        if (!Object.prototype.hasOwnProperty.call(this.widgetInstanceOverrideMap, legacyKey)) {
          this.widgetInstanceOverrideMap[legacyKey] = id;
        }
      }
    }

    if (value.constraints !== undefined) {
      const constraints = this.sanitizeConstraints(value.constraints, burnPath(path, "constraints"));
      if (constraints !== null) out.constraints = constraints;
    }
    for (const key of ["hidden", "locked"] as const) {
      const flag = value[key];
      if (flag !== undefined) {
        if (typeof flag === "boolean") {
          out[key] = flag;
          continue;
        }
        this.log.add("invalidValue", burnPath(path, key));
      }
      out[key] = false;
    }
    const themeRef = this.sanitizeThemeRef(value.themeRef, burnPath(path, "themeRef"));
    if (themeRef !== null) out.themeRef = themeRef;
    if (value.options !== undefined) {
      const options = this.sanitizeOptions(
        value.options,
        accountKind !== null,
        validScreenIds,
        screenIdMap,
        burnPath(path, "options"),
      );
      if (options !== null) out.options = options;
    }
    return out;
  }

  private sanitizeFrame(value: BurnJsonValue | undefined, path: string): BurnJsonObject | null {
    if (!isBurnJsonObject(value)) return null;
    const bounds: [string, number, number][] = [
      ["x", 0, LAYOUT_GRID_COLUMNS - 1],
      ["y", 0, 9999],
      ["w", 1, LAYOUT_GRID_COLUMNS],
      ["h", 1, 64],
    ];
    const out: BurnJsonObject = {};
    for (const [key, min, max] of bounds) {
      const raw = value[key];
      if (raw === undefined) return null;
      const num = this.integer(raw, min, max, burnPath(path, key));
      if (num === null) return null;
      out[key] = num;
    }
    for (const key of sortedKeys(value)) {
      if (key !== "x" && key !== "y" && key !== "w" && key !== "h") {
        this.log.add("droppedKey", burnPath(path, key));
      }
    }
    return out;
  }

  private sanitizeConstraints(value: BurnJsonValue, path: string): BurnJsonObject | null {
    if (!isBurnJsonObject(value)) {
      this.log.add("invalidValue", path);
      return null;
    }
    const out: BurnJsonObject = {};
    for (const key of sortedKeys(value)) {
      const keyPath = burnPath(path, key);
      let max: number;
      if (key === "minW" || key === "maxW") {
        max = LAYOUT_GRID_COLUMNS;
      } else if (key === "minH" || key === "maxH") {
        max = 64;
      } else {
        this.log.add("droppedKey", keyPath);
        continue;
      }
      const num = this.integer(value[key], 1, max, keyPath);
      if (num !== null) out[key] = num;
    }
    if (out.minW === undefined || out.minH === undefined) {
      this.log.add("invalidValue", path);
      return null;
    }
    return out;
  }

  private sanitizeOptions(
    value: BurnJsonValue,
    isAccountWidget: boolean,
    validScreenIds: ReadonlySet<string>,
    screenIdMap: ReadonlyMap<string, string>,
    path: string,
  ): BurnJsonObject | null {
    if (!isBurnJsonObject(value)) {
      this.log.add("droppedOption", path);
      return null;
    }
    const out: BurnJsonObject = {};
    let handledWindowsAction = false;

    for (const key of sortedKeys(value)) {
      const keyPath = burnPath(path, key);
      if (key === "clickActionType" || key === "clickActionTarget") {
        if (!handledWindowsAction) {
          handledWindowsAction = true;
          this.sanitizeWindowsClickAction(value, validScreenIds, screenIdMap, path, out);
        }
        continue;
      }

      if (Object.keys(out).length >= BURN_FILE_FORMAT.maxOptionsPerWidget) {
        this.log.add("droppedOption", keyPath);
        continue;
      }

      const rawValue = value[key];
      if (key === "click") {
        const safeClick = this.sanitizeMacClickAction(rawValue, validScreenIds, screenIdMap);
        if (safeClick !== null) {
          out[key] = safeClick;
        } else {
          this.log.add("droppedOption", keyPath);
        }
      } else if (BOOL_OPTION_KEYS.has(key)) {
        if (key === "customTitle" && isAccountWidget) {
          this.log.add("droppedOption", keyPath);
        } else if (typeof rawValue === "boolean") {
          out[key] = rawValue;
        } else {
          this.log.add("droppedOption", keyPath);
        }
      } else if (Object.prototype.hasOwnProperty.call(CHOICE_OPTIONS, key)) {
        if (typeof rawValue === "string" && CHOICE_OPTIONS[key].has(rawValue)) {
          out[key] = rawValue;
        } else {
          this.log.add("droppedOption", keyPath);
        }
      } else if (SAFE_ID_OPTION_KEYS.has(key)) {
        if (typeof rawValue === "string" && isSafeId(rawValue)) {
          out[key] = rawValue;
        } else {
          this.log.add("droppedOption", keyPath);
        }
      } else if (key === "buckets") {
        const num = this.integer(rawValue, 1, 366, keyPath);
        if (num !== null) out[key] = num;
      } else if (LIST_OPTION_KEYS.has(key)) {
        if (
          isBurnJsonArray(rawValue) &&
          rawValue.length <= BURN_FILE_FORMAT.maxListItems &&
          rawValue.every((item) => typeof item === "string" && isSafeId(item))
        ) {
          out[key] = rawValue;
        } else {
          this.log.add("droppedOption", keyPath);
        }
      } else {
        this.log.add("droppedOption", keyPath);
      }
    }
    return Object.keys(out).length === 0 ? null : out;
  }

  private sanitizeMacClickAction(
    value: BurnJsonValue,
    validScreenIds: ReadonlySet<string>,
    screenIdMap: ReadonlyMap<string, string>,
  ): string | null {
    if (typeof value !== "string") return null;
    if (SIMPLE_MAC_CLICK_ACTIONS.has(value)) return value;
    if (value.startsWith("screen:")) {
      const requested = value.slice("screen:".length);
      const mapped = screenIdMap.get(requested) ?? requested;
      if (isSafeId(mapped) && validScreenIds.has(mapped)) {
        return `screen:${mapped}`;
      }
    }
    return null;
  }

  private sanitizeWindowsClickAction(
    object: BurnJsonObject,
    validScreenIds: ReadonlySet<string>,
    screenIdMap: ReadonlyMap<string, string>,
    path: string,
    out: BurnJsonObject,
  ): void {
    const typePath = burnPath(path, "clickActionType");
    const targetPath = burnPath(path, "clickActionTarget");
    const rawType = object.clickActionType;
    if (typeof rawType !== "string") {
      if (rawType !== undefined) this.log.add("droppedOption", typePath);
      if (object.clickActionTarget !== undefined) this.log.add("droppedOption", targetPath);
      return;
    }

    if (SIMPLE_WINDOWS_CLICK_ACTIONS.has(rawType)) {
      if (Object.keys(out).length < BURN_FILE_FORMAT.maxOptionsPerWidget) {
        out.clickActionType = rawType;
      } else {
        this.log.add("droppedOption", typePath);
      }
      if (object.clickActionTarget !== undefined) {
        this.log.add("droppedOption", targetPath);
      }
      return;
    }

    if (rawType === "openSettings") {
      if (
        typeof object.clickActionTarget === "string" &&
        SAFE_SETTINGS_SECTIONS.has(object.clickActionTarget) &&
        Object.keys(out).length + 2 <= BURN_FILE_FORMAT.maxOptionsPerWidget
      ) {
        out.clickActionType = rawType;
        out.clickActionTarget = object.clickActionTarget;
        return;
      }
      this.log.add("droppedOption", typePath);
      if (object.clickActionTarget !== undefined) this.log.add("droppedOption", targetPath);
      return;
    }

    if (rawType === "openScreen") {
      if (typeof object.clickActionTarget === "string") {
        const mapped = screenIdMap.get(object.clickActionTarget) ?? object.clickActionTarget;
        if (
          isSafeId(mapped) &&
          validScreenIds.has(mapped) &&
          Object.keys(out).length + 2 <= BURN_FILE_FORMAT.maxOptionsPerWidget
        ) {
          out.clickActionType = rawType;
          out.clickActionTarget = mapped;
          return;
        }
      }
      this.log.add("droppedOption", typePath);
      if (object.clickActionTarget !== undefined) this.log.add("droppedOption", targetPath);
      return;
    }

    this.log.add("droppedOption", typePath);
    if (object.clickActionTarget !== undefined) this.log.add("droppedOption", targetPath);
  }

  private sanitizeGroup(
    value: BurnJsonValue,
    index: number,
    path: string,
    assigned: Set<string>,
    widgetMap: ReadonlyMap<string, string>,
  ): BurnJsonObject | null {
    if (!isBurnJsonObject(value) || !isBurnJsonArray(value.widgetIds)) {
      this.log.add("invalidValue", path);
      return null;
    }
    if (value.widgetIds.length > BURN_FILE_FORMAT.maxWidgetsPerScreen) {
      throw new BurnFileError("limitExceeded", burnPath(path, "widgetIds"), "Too many group members.");
    }
    for (const key of sortedKeys(value)) {
      if (!GROUP_KEYS.has(key)) {
        this.log.add("droppedKey", burnPath(path, key));
      }
    }
    const memberIds: string[] = [];
    const seen = new Set<string>();
    for (const member of value.widgetIds) {
      if (typeof member === "string") {
        const mapped = widgetMap.get(member);
        if (mapped !== undefined && !seen.has(mapped)) {
          seen.add(mapped);
          memberIds.push(mapped);
        }
      }
    }
    if (memberIds.length === 0) {
      this.log.add("invalidValue", burnPath(path, "widgetIds"));
      return null;
    }
    const out: BurnJsonObject = { widgetIds: memberIds };
    out.id = this.assignId(
      typeof value.id === "string" ? value.id : undefined,
      "group",
      false,
      assigned,
      burnPath(path, "id"),
    );
    out.name = this.label(value.name, `Group ${index + 1}`, burnPath(path, "name"));
    if (value.collapsed !== undefined && typeof value.collapsed !== "boolean") {
      this.log.add("invalidValue", burnPath(path, "collapsed"));
    }
    out.collapsed = typeof value.collapsed === "boolean" ? value.collapsed : false;
    const themeRef = this.sanitizeThemeRef(value.themeRef, burnPath(path, "themeRef"));
    if (themeRef !== null) out.themeRef = themeRef;
    return out;
  }

  private sanitizeThemeRef(
    value: BurnJsonValue | undefined,
    path: string,
  ): BurnJsonObject | null {
    if (value === undefined) return null;
    if (!isBurnJsonObject(value)) {
      this.log.add("invalidValue", path);
      return null;
    }
    const out: BurnJsonObject = {};
    for (const key of sortedKeys(value)) {
      const keyPath = burnPath(path, key);
      const raw = value[key];
      if (key === "themeId") {
        if (
          typeof raw === "string" &&
          (isSafeId(raw) || (this.allowsEmbeddedTheme && raw === BURN_FILE_FORMAT.embeddedThemeId))
        ) {
          out.themeId = raw;
        } else {
          this.log.add("invalidValue", keyPath);
        }
      } else if (key === "appearance") {
        if (typeof raw === "string" && APPEARANCES.has(raw)) {
          out.appearance = raw;
        } else {
          this.log.add("invalidValue", keyPath);
        }
      } else if (key === "surfaceToken") {
        if (
          typeof raw === "string" &&
          BURN_THEME_COLOR_TOKENS.has(raw) &&
          !BURN_THEME_PLATFORM_TOKENS.has(raw)
        ) {
          out.surfaceToken = raw;
        } else {
          this.log.add("invalidValue", keyPath);
        }
      } else {
        this.log.add("droppedKey", keyPath);
      }
    }
    return Object.keys(out).length === 0 ? null : out;
  }

  private accountTarget(slot: BurnAccountSlot, path: string): string {
    const key = accountSlotKey(slot);
    if (this.mode === "import") {
      if (!this.accountSlotSet.has(key)) {
        this.accountSlotSet.add(key);
        this.accountSlots.push(slot);
      }
      this.accountWidgetCounts.set(key, (this.accountWidgetCounts.get(key) ?? 0) + 1);
      return slot.id;
    }

    this.log.add("anonymizedAccount", path);
    let placeholder = this.accountPlaceholders.get(key);
    let portableSlot: BurnAccountSlot;
    if (placeholder !== undefined) {
      portableSlot = { kind: slot.kind, id: placeholder };
    } else {
      const base = slot.kind === "account" ? "account" : "account-group";
      const count = this.accountSlots.filter((s) => s.kind === slot.kind).length + 1;
      placeholder = `${base}-${count}`;
      portableSlot = { kind: slot.kind, id: placeholder };
      this.accountPlaceholders.set(key, placeholder);
      this.accountSlotSet.add(accountSlotKey(portableSlot));
      this.accountSlots.push(portableSlot);
      if (slot.kind === "account") {
        const provider = this.inferAllowedProvider(slot.id);
        if (provider !== null) {
          this.accountProviders.set(accountSlotKey(portableSlot), provider);
        }
      }
    }
    const portableKey = accountSlotKey(portableSlot);
    this.accountWidgetCounts.set(portableKey, (this.accountWidgetCounts.get(portableKey) ?? 0) + 1);
    return placeholder;
  }

  private inferAllowedProvider(localAccountId: string): string | null {
    if (Object.prototype.hasOwnProperty.call(this.localAccountProviders, localAccountId)) {
      const explicit = this.localAccountProviders[localAccountId];
      if (KNOWN_PROVIDERS.has(explicit)) return explicit;
    }
    const slash = localAccountId.indexOf("/");
    if (slash > 0) {
      const prefix = localAccountId.slice(0, slash).toLowerCase();
      if (KNOWN_PROVIDERS.has(prefix)) return prefix;
    }
    return null;
  }

  private assignId(
    original: string | undefined,
    prefix: string,
    forceGenerate: boolean,
    assigned: Set<string>,
    path: string,
  ): string {
    if (
      !forceGenerate &&
      original !== undefined &&
      isSafeId(original) &&
      !looksPersonal(original) &&
      !assigned.has(original)
    ) {
      assigned.add(original);
      return original;
    }
    this.log.add("renamedId", path);
    const union = new Set<string>(assigned);
    for (const id of this.reservedIds) union.add(id);
    const generated = nextNumberedId(prefix, union);
    assigned.add(generated);
    return generated;
  }

  private label(value: BurnJsonValue | undefined, fallback: string, path: string): string {
    if (typeof value === "string" && isShareableLabel(value)) return value;
    this.log.add("replacedName", path);
    return fallback;
  }

  private integer(
    value: BurnJsonValue,
    min: number,
    max: number,
    path: string,
  ): number | null {
    if (typeof value !== "number" || !Number.isFinite(value) || Math.round(value) !== value || Math.abs(value) >= 1e9) {
      this.log.add("invalidValue", path);
      return null;
    }
    const raw = Math.trunc(value);
    const clamped = Math.min(Math.max(raw, min), max);
    if (clamped !== raw) this.log.add("clamped", path);
    return clamped;
  }
}

export function collectIds(value: BurnJsonValue): Set<string> {
  const ids = new Set<string>();
  const walk = (node: BurnJsonValue): void => {
    if (isBurnJsonObject(node)) {
      if (typeof node.id === "string") ids.add(node.id);
      for (const child of Object.values(node)) walk(child);
    } else if (isBurnJsonArray(node)) {
      for (const item of node) walk(item);
    }
  };
  walk(value);
  return ids;
}
