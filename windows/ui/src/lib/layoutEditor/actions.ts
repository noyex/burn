import type { LayoutOptionValue, LayoutScreen, LayoutWidget } from "../layoutEngine";
import type {
  LayoutClickAction,
  LayoutClickActionType,
  LayoutIconId,
  LayoutKnownUrlKey,
  LayoutSettingsSection,
  LayoutSurfaceToken,
  WidgetClickActionEvent,
  WidgetDensityOption,
  WidgetDisplayOptions,
} from "./types";
import { LAYOUT_ICON_IDS, LAYOUT_SURFACE_TOKENS } from "./types";

const ALLOWED_ACTION_TYPES = new Set<LayoutClickActionType>([
  "none",
  "openScreen",
  "refreshSource",
  "copySummary",
  "openSettings",
  "toggleExpanded",
  "openKnownUrl",
]);

const ALLOWED_SETTINGS_SECTIONS = new Set<LayoutSettingsSection>([
  "general",
  "providers",
  "accounts",
  "themes",
  "layout",
]);

/**
 * Strict allowlist of external HTTPS destinations.
 * Arbitrary URLs, file paths, protocol handlers, and shell commands are never permitted.
 */
export const KNOWN_SAFE_URLS: Readonly<Record<LayoutKnownUrlKey, { label: string; url: string }>> = {
  "claude-console": { label: "Claude Console", url: "https://console.anthropic.com/" },
  "openai-usage": { label: "OpenAI Usage", url: "https://platform.openai.com/usage" },
  "cursor-billing": { label: "Cursor Billing", url: "https://www.cursor.com/settings" },
  "antigravity-docs": { label: "Antigravity Docs", url: "https://antigravity.google/" },
};

export const CLICK_ACTION_OPTIONS: readonly { type: LayoutClickActionType; label: string; description: string }[] = [
  { type: "none", label: "No action", description: "Card stays informational only" },
  { type: "openScreen", label: "Open screen", description: "Switch to another screen in this profile" },
  { type: "refreshSource", label: "Refresh data", description: "Request a fresh sync for this source" },
  { type: "copySummary", label: "Copy summary", description: "Copy this widget's metric text to clipboard" },
  { type: "openSettings", label: "Open settings", description: "Jump to a Burn settings section" },
  { type: "toggleExpanded", label: "Toggle panel width", description: "Switch between compact and wide panel" },
  { type: "openKnownUrl", label: "Open provider dashboard", description: "Open an allowlisted HTTPS dashboard" },
];

export const SETTINGS_SECTION_OPTIONS: readonly { id: LayoutSettingsSection; label: string }[] = [
  { id: "general", label: "General" },
  { id: "providers", label: "Providers" },
  { id: "accounts", label: "Accounts" },
  { id: "themes", label: "Themes" },
  { id: "layout", label: "Layout" },
];

const KNOWN_URL_KEYS = new Set<string>(Object.keys(KNOWN_SAFE_URLS));
const ICON_SET = new Set<string>(LAYOUT_ICON_IDS);
const SURFACE_SET = new Set<string>(LAYOUT_SURFACE_TOKENS);
const DENSITY_SET = new Set<WidgetDensityOption>(["comfortable", "compact", "minimal"]);

/** Patterns rejected inside target identifiers to prevent injection or command smuggling. */
const SAFE_ID_PATTERN = /^[a-zA-Z0-9._:-]{1,80}$/;

/**
 * Extracts and validates a safe click action from `widget.options`.
 * Any unknown action type, shell command option, or unsafe target is safely normalized to `"none"`.
 */
export function sanitizeClickAction(
  options: Record<string, LayoutOptionValue> | undefined,
  availableScreens?: readonly LayoutScreen[],
): LayoutClickAction {
  if (!options) return { type: "none" };
  const rawType = typeof options.clickActionType === "string" ? options.clickActionType : "none";
  if (!ALLOWED_ACTION_TYPES.has(rawType as LayoutClickActionType)) {
    return { type: "none" };
  }
  const type = rawType as LayoutClickActionType;
  const rawTarget = typeof options.clickActionTarget === "string" ? options.clickActionTarget.trim() : "";

  switch (type) {
    case "none":
    case "refreshSource":
    case "copySummary":
    case "toggleExpanded":
      return { type };

    case "openScreen": {
      if (!SAFE_ID_PATTERN.test(rawTarget)) return { type: "none" };
      if (availableScreens && !availableScreens.some((s) => s.id === rawTarget)) {
        return { type: "none" };
      }
      return { type, target: rawTarget };
    }

    case "openSettings": {
      const section = ALLOWED_SETTINGS_SECTIONS.has(rawTarget as LayoutSettingsSection)
        ? (rawTarget as LayoutSettingsSection)
        : "general";
      return { type, target: section };
    }

    case "openKnownUrl": {
      if (!KNOWN_URL_KEYS.has(rawTarget)) {
        return { type: "none" };
      }
      return { type, target: rawTarget };
    }
  }
}

/** Writes a validated click action into a mutable `LayoutWidget.options` map and strips disallowed keys. */
export function writeClickActionToOptions(
  options: Record<string, LayoutOptionValue>,
  action: LayoutClickAction,
  availableScreens?: readonly LayoutScreen[],
): void {
  // Always strip legacy or disallowed arbitrary execution keys if present.
  delete options.command;
  delete options.shellCommand;
  delete options.exec;
  delete options.script;
  delete options.customUrl;

  const clean = sanitizeClickAction(
    {
      clickActionType: action.type,
      ...(action.target !== undefined ? { clickActionTarget: action.target } : {}),
    },
    availableScreens,
  );

  if (clean.type === "none") {
    delete options.clickActionType;
    delete options.clickActionTarget;
    return;
  }

  options.clickActionType = clean.type;
  if (clean.target) {
    options.clickActionTarget = clean.target;
  } else {
    delete options.clickActionTarget;
  }
}

export function resolveKnownUrl(key: string | undefined): string | undefined {
  if (!key || !KNOWN_URL_KEYS.has(key)) return undefined;
  return KNOWN_SAFE_URLS[key as LayoutKnownUrlKey].url;
}

export function buildWidgetClickEvent(
  widget: LayoutWidget,
  availableScreens?: readonly LayoutScreen[],
): WidgetClickActionEvent | null {
  const action = sanitizeClickAction(widget.options, availableScreens);
  if (action.type === "none") return null;
  const resolvedUrl = action.type === "openKnownUrl" ? resolveKnownUrl(action.target) : undefined;
  if (action.type === "openKnownUrl" && !resolvedUrl) return null;
  return { widget, action, resolvedUrl };
}

export function readDisplayOptions(options: Record<string, LayoutOptionValue> | undefined): WidgetDisplayOptions {
  const rawIcon = typeof options?.icon === "string" ? options.icon : undefined;
  const icon = rawIcon && ICON_SET.has(rawIcon) ? (rawIcon as LayoutIconId) : undefined;
  const rawSubtitle = typeof options?.subtitle === "string" ? options.subtitle.trim() : "";
  const rawDensity = typeof options?.density === "string" ? options.density : "comfortable";
  const density: WidgetDensityOption = DENSITY_SET.has(rawDensity as WidgetDensityOption)
    ? (rawDensity as WidgetDensityOption)
    : "comfortable";

  return {
    ...(icon ? { icon } : {}),
    ...(rawSubtitle.length > 0 ? { subtitle: rawSubtitle } : {}),
    density,
    showProgress: typeof options?.showProgress === "boolean" ? options.showProgress : true,
    showReset: typeof options?.showReset === "boolean" ? options.showReset : true,
    showBadge: typeof options?.showBadge === "boolean" ? options.showBadge : true,
    showSparkline: typeof options?.showSparkline === "boolean" ? options.showSparkline : true,
    showHeader: typeof options?.showHeader === "boolean" ? options.showHeader : true,
  };
}

export function writeDisplayOptions(
  options: Record<string, LayoutOptionValue>,
  patch: Partial<WidgetDisplayOptions>,
): void {
  if ("icon" in patch) {
    if (patch.icon && ICON_SET.has(patch.icon)) options.icon = patch.icon;
    else delete options.icon;
  }
  if ("subtitle" in patch) {
    const trimmed = patch.subtitle?.trim() ?? "";
    if (trimmed.length > 0) options.subtitle = trimmed.slice(0, 80);
    else delete options.subtitle;
  }
  if (patch.density !== undefined && DENSITY_SET.has(patch.density)) {
    options.density = patch.density;
  }
  if (patch.showProgress !== undefined) options.showProgress = patch.showProgress;
  if (patch.showReset !== undefined) options.showReset = patch.showReset;
  if (patch.showBadge !== undefined) options.showBadge = patch.showBadge;
  if (patch.showSparkline !== undefined) options.showSparkline = patch.showSparkline;
  if (patch.showHeader !== undefined) options.showHeader = patch.showHeader;
}

export function sanitizeSurfaceToken(token: string | undefined, fallback: LayoutSurfaceToken = "neutral"): LayoutSurfaceToken {
  if (token && SURFACE_SET.has(token)) {
    return token as LayoutSurfaceToken;
  }
  return fallback;
}

export function surfaceTokenUsesInkVar(token: LayoutSurfaceToken): boolean {
  return token === "coral" || token === "mono" || token === "lavender" || token === "sky" || token === "accent";
}
