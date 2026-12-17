/**
 * Bridges PR #50 canonical layout IDs (`screen-usage`, `w-usage-provider-codex`, ...)
 * with PR #52 legacy theme override scopes (`usage`, `shelf`, `codex`, `spend`, ...).
 *
 * Rules:
 * - Never rewrites user theme files.
 * - Converted original screens and widgets receive their legacy scope as a fallback so existing
 *   user themes keep working unchanged.
 * - Duplicated screens/widgets and newly created tiles have independent stable IDs and NO legacy
 *   instance fallback, so styling a duplicate never collides with the original.
 */

import { accountGroupTileId, accountTileId, accountViews, missingAccountName } from "../accountTiles";
import type {
  LayoutDocument,
  LayoutScreen,
  LayoutWidget,
  LayoutWidgetKind,
} from "../layoutEngine";
import {
  PROVIDERS,
  PROVIDER_NAME,
  type ProviderId,
  type Snapshot,
  type ThemeScopeContext,
  type ThemeScopeOption,
  type ThemeStudioScopeCatalog,
} from "../types";

const PROVIDER_SET = new Set<string>(PROVIDERS);

const WIDGET_TYPE_SCOPE_LABEL: Record<string, string> = {
  "provider-card": "Provider cards",
  spend: "Spend summary",
  "account-card": "Account tiles",
  "account-group": "Account groups",
  "usage-breakdown": "Usage breakdown",
  system: "System tiles",
  proxy: "Proxy status",
  "tool-launcher": "Quick actions",
  "shelf-preview": "Shelf preview",
  custom: "Custom tiles",
};

/** Deterministic, safe canonical widget ID for an account tile projected onto Usage. */
export function canonicalAccountWidgetId(accountId: string, screenPrefix = "usage"): string {
  return `w-${screenPrefix}-account-${encodeTargetSlug(accountId)}`;
}

/** Deterministic, safe canonical widget ID for an account group tile projected onto Usage. */
export function canonicalGroupWidgetId(groupId: string, screenPrefix = "usage"): string {
  return `w-${screenPrefix}-group-${encodeTargetSlug(groupId)}`;
}

function encodeTargetSlug(raw: string): string {
  const clean = raw
    .trim()
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "");
  // Keep readable prefix + short deterministic hash so distinct IDs never collide after slugging.
  let hash = 2166136261;
  for (let i = 0; i < raw.length; i++) {
    hash ^= raw.charCodeAt(i);
    hash = Math.imul(hash, 16777619);
  }
  const suffix = (hash >>> 0).toString(36);
  const head = (clean || "item").slice(0, 32);
  return `${head}-${suffix}`;
}

/**
 * Resolves the screen theme scope for `screen`.
 * Only canonical original built-in screen IDs receive legacy fallbacks (`usage`, `shelf`, etc.).
 */
export function resolveScreenScope(screen: Pick<LayoutScreen, "id" | "builtInRole">): ThemeScopeContext {
  switch (screen.id) {
    case "screen-usage":
      return { screen: "screen-usage", screenFallback: "usage" };
    case "screen-shelf":
      return { screen: "screen-shelf", screenFallback: "shelf" };
    case "screen-dashboard":
      return { screen: "screen-dashboard", screenFallback: "dashboard" };
    case "screen-system":
      return { screen: "screen-system", screenFallback: "system" };
    default:
      return { screen: screen.id };
  }
}

/** Maps a Burn 2.0 `LayoutWidgetKind` to PR #52 kebab-case `widget-types` scope names. */
export function resolveWidgetTypeScope(kind: LayoutWidgetKind): ThemeScopeContext {
  switch (kind) {
    case "providerCard":
    case "providerTile":
      return { widgetType: "provider-card", widgetTypeFallback: kind };
    case "spendSummary":
      return { widgetType: "spend", widgetTypeFallback: "spendSummary" };
    case "accountCard":
      return { widgetType: "account-card", widgetTypeFallback: "accountCard" };
    case "accountGroupSummary":
      return { widgetType: "account-group", widgetTypeFallback: "accountGroupSummary" };
    case "usageBreakdown":
      return { widgetType: "usage-breakdown", widgetTypeFallback: "usageBreakdown" };
    case "resourceMetric":
    case "resourceOverview":
      return { widgetType: "system", widgetTypeFallback: kind };
    case "proxyStatus":
      return { widgetType: "proxy", widgetTypeFallback: "proxyStatus" };
    case "toolLauncher":
      return { widgetType: "tool-launcher", widgetTypeFallback: "toolLauncher" };
    case "shelfPreview":
      return { widgetType: "shelf-preview", widgetTypeFallback: "shelfPreview" };
    case "custom":
      return { widgetType: "custom" };
  }
}

/**
 * Resolves the widget-instance theme scope for `widget`.
 * Only exact converted original Usage widget IDs inherit legacy PR #52 instance keys
 * (`claude`, `codex`, `cursor`, `antigravity`, `spend`, `account:<id>`, `group:<id>`).
 * Duplicates (`*-copy*`) and newly added widgets always use their own independent `widget.id` only.
 */
export function resolveWidgetInstanceScope(widget: LayoutWidget): ThemeScopeContext {
  const { id, source } = widget;

  if (
    source.domain === "provider" &&
    PROVIDER_SET.has(source.targetId) &&
    id === `w-usage-provider-${source.targetId}`
  ) {
    return { widgetInstance: id, widgetInstanceFallback: source.targetId };
  }

  if (source.domain === "spend" && id === "w-usage-spend") {
    return { widgetInstance: id, widgetInstanceFallback: "spend" };
  }

  if (source.domain === "account" && id === canonicalAccountWidgetId(source.targetId, "usage")) {
    return { widgetInstance: id, widgetInstanceFallback: accountTileId(source.targetId) };
  }

  if (source.domain === "accountGroup" && id === canonicalGroupWidgetId(source.targetId, "usage")) {
    return { widgetInstance: id, widgetInstanceFallback: accountGroupTileId(source.targetId) };
  }

  return { widgetInstance: id };
}

/** Full combined scope context for a widget mounted on a given screen. */
export function resolveWidgetFullScope(screen: LayoutScreen, widget: LayoutWidget): ThemeScopeContext {
  return {
    ...resolveScreenScope(screen),
    ...resolveWidgetTypeScope(widget.kind),
    ...resolveWidgetInstanceScope(widget),
  };
}

/** Resolves the live, friendly human name for a widget (tracking live account/group renames). */
export function friendlyWidgetLabel(widget: LayoutWidget, snap: Snapshot): string {
  if (widget.options?.customTitle === true && widget.title?.trim()) {
    return widget.title.trim();
  }
  const { domain, targetId } = widget.source;
  if (domain === "accountGroup") {
    const group = snap.settings.accountSettings.groups.find((g) => g.id === targetId);
    if (group) return group.name.trim() || "Account group";
    return widget.title?.trim() || "Account group";
  }
  if (domain === "account") {
    const live = accountViews(snap).find((a) => a.snapshot.account.id === targetId);
    if (live) return live.name;
    return missingAccountName(snap.settings, targetId);
  }
  if (domain === "provider" && PROVIDER_SET.has(targetId)) {
    return widget.title?.trim() || PROVIDER_NAME[targetId as ProviderId];
  }
  if (domain === "spend") {
    return widget.title?.trim() || "Spent";
  }
  return widget.title?.trim() || targetId;
}

/**
 * Builds friendly-named screen, widget-type, and widget-instance options for Theme Studio
 * from the active profile in `document` and live `snap`.
 */
export function buildThemeStudioScopeCatalog(
  document: LayoutDocument,
  snap: Snapshot,
): ThemeStudioScopeCatalog {
  const profile =
    document.profiles.find((p) => p.id === document.activeProfileId) ?? document.profiles[0];
  if (!profile) {
    return { screens: [], widgetTypes: [], widgetInstances: [] };
  }

  const screens: ThemeScopeOption[] = profile.screens.map((screen) => {
    const scope = resolveScreenScope(screen);
    return {
      id: screen.id,
      label: screen.name,
      screenId: screen.id,
      ...(scope.screenFallback ? { fallbackId: scope.screenFallback } : {}),
    };
  });

  const typeOrder = [
    "provider-card",
    "account-group",
    "account-card",
    "spend",
    "usage-breakdown",
    "system",
    "proxy",
    "tool-launcher",
    "custom",
  ];
  const seenTypes = new Set<string>();
  const widgetTypes: ThemeScopeOption[] = [];
  const pushType = (typeId: string, fallbackId?: string) => {
    if (seenTypes.has(typeId)) return;
    seenTypes.add(typeId);
    widgetTypes.push({
      id: typeId,
      label: WIDGET_TYPE_SCOPE_LABEL[typeId] ?? typeId,
      ...(fallbackId ? { fallbackId } : {}),
    });
  };
  for (const screen of profile.screens) {
    for (const widget of screen.widgets) {
      const ts = resolveWidgetTypeScope(widget.kind);
      if (ts.widgetType) pushType(ts.widgetType, ts.widgetTypeFallback);
    }
  }
  for (const id of typeOrder) pushType(id);

  const widgetInstances: ThemeScopeOption[] = [];
  for (const screen of profile.screens) {
    const counts = new Map<string, number>();
    for (const widget of screen.widgets) {
      const base = friendlyWidgetLabel(widget, snap);
      const count = (counts.get(base) ?? 0) + 1;
      counts.set(base, count);
      const displayName = count > 1 ? `${base} #${count}` : base;
      const suffix = widget.hidden ? `${screen.name}, hidden` : screen.name;
      const instScope = resolveWidgetInstanceScope(widget);
      widgetInstances.push({
        id: widget.id,
        label: `${displayName} (${suffix})`,
        screenId: screen.id,
        ...(instScope.widgetInstanceFallback ? { fallbackId: instScope.widgetInstanceFallback } : {}),
      });
    }
  }

  return { screens, widgetTypes, widgetInstances };
}
