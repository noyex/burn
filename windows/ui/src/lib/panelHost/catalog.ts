/**
 * Live Burn panel data catalog & reconciliation engine.
 *
 * Keeps `App.svelte` decoupled from layout engine internals while providing:
 * - Real provider, account, account group, usage/spend, and Shelf wiring
 * - Clean optional hooks (`PanelExternalDataProvider`) for future native system metrics & CLI proxy
 * - Zero fake unsupported metrics in production
 * - Full preservation of legacy settings, account management, styles, placement on rename/offline
 */

import {
  accountViews,
  groupAvailability,
  missingAccountName,
  usageAccountTiles,
  type AccountView,
  type GroupMember,
} from "../accountTiles";
import { money, remaining, reset, tokens } from "../format";
import { BRAND } from "../level";
import { cardWindow, pickWindow } from "../layout";
import { cardWindowId } from "../settings";
import {
  DEFAULT_ICON_OPTIONS,
  DEFAULT_SURFACE_TOKEN_OPTIONS,
  type LayoutDataCatalog,
  type LayoutIconId,
  type LayoutMetricOption,
  type LayoutSourceOption,
  type LayoutSurfaceToken,
  type WidgetLibraryTemplate,
  type WidgetSyntheticDatum,
} from "../layoutEditor";
import {
  LAYOUT_GRID_COLUMNS,
  convertLegacyLayout,
  normalizeLayoutDocument,
  packScreen,
  snapshotFromLegacySettings,
  type LayoutDocument,
  type LayoutProfile,
  type LayoutScreen,
  type LayoutWidget,
} from "../layoutEngine";
import {
  PROVIDERS,
  PROVIDER_NAME,
  limitsOf,
  type AccountGroup,
  type AccountGroupLayout,
  type AccountIcon,
  type Period,
  type ProviderId,
  type Snapshot,
} from "../types";
import { canonicalAccountWidgetId, canonicalGroupWidgetId, friendlyWidgetLabel } from "./scopes";

export interface ExternalMetricColumn {
  id: string;
  label: string;
  value: string;
  unit?: string;
  progress?: number;
  status?: "normal" | "warn" | "full";
  available: boolean;
}

export interface ExternalMetricRow {
  id: string;
  label: string;
  value: string;
  meta?: string;
  tone?: "primary" | "secondary";
}

export interface ExternalMetricReading {
  primaryValue: string;
  primaryUnit?: string;
  primaryLabel: string;
  secondaryValue?: string;
  badge?: string;
  progress?: number;
  sparkline?: readonly number[];
  status?: "normal" | "warn" | "full";
  columns?: readonly ExternalMetricColumn[];
  rows?: readonly ExternalMetricRow[];
  tooltip?: string;
  available?: boolean;
}

/**
 * Clean integration boundary for upcoming backends (native Windows system metrics, CLI proxy,
 * custom refresh/URL handlers) without coupling them into App.svelte or inventing fake data.
 */
export interface PanelExternalDataProvider {
  /** Live values can change between structural catalog rebuilds. */
  currentSnapshot?: () => Snapshot | null;
  resolveSystemMetric?: (targetId: string, scope?: string) => ExternalMetricReading | null;
  resolveProxyStatus?: (targetId: string, scope?: string) => ExternalMetricReading | null;
  onRefreshSource?: (widget: LayoutWidget) => void | Promise<void>;
  onOpenExternalUrl?: (url: string) => void | Promise<void>;
}

const GROUP_LAYOUT_LABELS: Record<AccountGroupLayout, string> = {
  separate: "Separate tiles",
  stacked: "Stacked",
  compact: "Compact",
  combined: "Combined availability",
};

const GROUP_LAYOUT_METRICS: readonly LayoutMetricOption[] = [
  { id: "group-default", label: "Group setting" },
  { id: "stacked", label: "Stacked" },
  { id: "compact", label: "Compact" },
  { id: "combined", label: "Combined availability" },
  { id: "separate", label: "Separate tiles" },
];

const PROVIDER_DEFAULT_ICON: Record<ProviderId, LayoutIconId> = {
  claude: "sparkles",
  codex: "bolt",
  cursor: "gauge",
  antigravity: "flame",
};

export function mapAccountIconToLayoutIcon(icon: AccountIcon | null | undefined, fallback: LayoutIconId = "user"): LayoutIconId {
  switch (icon) {
    case "person":
      return "user";
    case "briefcase":
      return "layers";
    case "star":
      return "star";
    default:
      return fallback;
  }
}

export function isKnownGroupLayout(value: string | undefined): value is AccountGroupLayout {
  return value === "separate" || value === "stacked" || value === "compact" || value === "combined";
}

/** Resolves live + offline member rows for an account group using the same visibility rules as #57. */
export function resolveGroupMembers(snap: Snapshot, group: AccountGroup): GroupMember[] {
  const accounts = accountViews(snap);
  const byId = new Map(accounts.map((a) => [a.snapshot.account.id, a]));
  return [...new Set(group.accountIDs)]
    .filter((id) => {
      const provider = PROVIDERS.find((p) => id.startsWith(`${p}/`));
      const pref = snap.settings.accountSettings.preferences[id];
      return pref?.showsInPanel ?? !(provider && snap.settings.panelHidden.includes(provider));
    })
    .map((id) => {
      const account = byId.get(id) ?? null;
      return {
        id,
        name: account?.name ?? missingAccountName(snap.settings, id),
        account,
      };
    });
}

function defaultGroupRowHeight(group: AccountGroup, memberCount: number): number {
  const layout = group.layout ?? "stacked";
  if (layout === "combined") return 2;
  if (layout === "compact") return Math.min(4, Math.max(2, Math.ceil((memberCount + 1) / 2)));
  return Math.min(5, Math.max(2, memberCount + 1));
}

function providerMetrics(snap: Snapshot, p: ProviderId): LayoutMetricOption[] {
  const opts: LayoutMetricOption[] = [{ id: "highest", label: "Closest to limit" }];
  const limits = limitsOf(snap.limits[p]);
  if (limits) {
    for (const w of limits.windows) {
      if (!opts.some((m) => m.id === w.id)) {
        opts.push({ id: w.id, label: w.label });
      }
    }
  } else {
    if (p === "claude" || p === "antigravity") {
      opts.push({ id: "5h", label: "5h" }, { id: "week", label: "Week" });
    } else if (p === "cursor") {
      opts.push({ id: "total", label: "Month" }, { id: "api", label: "API" });
    } else {
      opts.push({ id: "5h", label: "5h" }, { id: "month", label: "Month" });
    }
  }
  return opts;
}

function accountMetrics(account: AccountView | null): LayoutMetricOption[] {
  const opts: LayoutMetricOption[] = [
    { id: "account-default", label: "Account setting" },
    { id: "highest", label: "Closest to limit" },
  ];
  const limits = account ? limitsOf(account.snapshot.state) : null;
  if (limits) {
    for (const w of limits.windows) {
      if (!opts.some((m) => m.id === w.id)) {
        opts.push({ id: w.id, label: w.label });
      }
    }
  }
  return opts;
}

/**
 * Builds the live Burn panel catalog from `snap` (real providers, real accounts, real groups,
 * real spend/usage, and honest system/proxy integration slots; never fake synthetic accounts).
 */
export function buildLivePanelCatalog(
  snap: Snapshot,
  document?: LayoutDocument,
  hostData?: PanelExternalDataProvider,
): LayoutDataCatalog {
  const accounts = accountViews(snap);
  const accountsById = new Map(accounts.map((a) => [a.snapshot.account.id, a]));
  const groups = snap.settings.accountSettings.groups;
  const groupsById = new Map(groups.map((g) => [g.id, g]));

  const sources: LayoutSourceOption[] = [];
  const templates: WidgetLibraryTemplate[] = [];

  // 1. Real providers
  for (const p of PROVIDERS) {
    const color = snap.settings.cardColors[p] ?? BRAND[p];
    const limits = limitsOf(snap.limits[p]);
    const connected = snap.connected.includes(p);
    const defaultWindow = snap.settings.cardWindows[p] ?? cardWindowId(snap.settings, p);
    sources.push({
      domain: "provider",
      targetId: p,
      label: PROVIDER_NAME[p],
      description: connected
        ? limits?.plan
          ? `${PROVIDER_NAME[p]} ${limits.plan}`
          : `${PROVIDER_NAME[p]} limits`
        : `${PROVIDER_NAME[p]} (not signed in)`,
      defaultIcon: PROVIDER_DEFAULT_ICON[p],
      defaultSurfaceToken: color,
      metrics: providerMetrics(snap, p),
    });
    templates.push({
      id: `tpl-provider-${p}`,
      category: "Providers",
      kind: "providerCard",
      title: PROVIDER_NAME[p],
      description: connected
        ? limits?.plan
          ? `Live ${limits.plan} quota card`
          : `Live ${PROVIDER_NAME[p]} quota card`
        : `Sign in to track ${PROVIDER_NAME[p]} limits`,
      icon: PROVIDER_DEFAULT_ICON[p],
      surfaceToken: color,
      source: { domain: "provider", targetId: p, scope: defaultWindow },
      defaultSize: { w: 6, h: 2 },
      tags: ["provider", p, PROVIDER_NAME[p].toLowerCase(), "limit", "quota"],
    });
  }

  // 2. Real account groups from #57
  for (const group of groups) {
    const label = group.name.trim() || "Account group";
    const layout = group.layout ?? "stacked";
    const members = resolveGroupMembers(snap, group);
    const surfaceToken: LayoutSurfaceToken = group.color ?? "neutral";
    const icon = mapAccountIconToLayoutIcon(group.icon, "users");
    sources.push({
      domain: "accountGroup",
      targetId: group.id,
      label,
      description: `${group.accountIDs.length} ${group.accountIDs.length === 1 ? "account" : "accounts"} · ${GROUP_LAYOUT_LABELS[layout]}`,
      defaultIcon: icon,
      defaultSurfaceToken: surfaceToken,
      metrics: GROUP_LAYOUT_METRICS,
    });
    templates.push({
      id: `tpl-account-group-${group.id}`,
      category: "Accounts",
      kind: "accountGroupSummary",
      title: label,
      description: `${group.accountIDs.length} ${group.accountIDs.length === 1 ? "account" : "accounts"} · ${GROUP_LAYOUT_LABELS[layout]}`,
      icon,
      surfaceToken,
      source: { domain: "accountGroup", targetId: group.id, scope: "group-default" },
      defaultSize: { w: 12, h: defaultGroupRowHeight(group, members.length || group.accountIDs.length) },
      tags: ["account", "group", label.toLowerCase(), layout],
    });
  }

  // 3. Real individual accounts from #57
  const seenAccountIds = new Set<string>();
  for (const account of accounts) {
    const id = account.snapshot.account.id;
    seenAccountIds.add(id);
    const providerLabel = PROVIDER_NAME[account.snapshot.account.provider];
    const icon = mapAccountIconToLayoutIcon(account.icon, "user");
    sources.push({
      domain: "account",
      targetId: id,
      label: `${account.name} · ${providerLabel}`,
      description: account.plan ? `${providerLabel} ${account.plan}` : account.status,
      defaultIcon: icon,
      defaultSurfaceToken: account.color,
      metrics: accountMetrics(account),
    });
    templates.push({
      id: `tpl-account-${canonicalAccountWidgetId(id, "tpl")}`,
      category: "Accounts",
      kind: "accountCard",
      title: account.name,
      description: `${providerLabel}${account.plan ? ` · ${account.plan}` : ""}${account.status !== "Connected" ? ` · ${account.status}` : ""}`,
      icon,
      surfaceToken: account.color,
      source: { domain: "account", targetId: id, scope: "account-default" },
      defaultSize: { w: 6, h: 2 },
      tags: ["account", account.name.toLowerCase(), account.snapshot.account.provider, providerLabel.toLowerCase()],
    });
  }

  // Keep offline accounts & removed groups referenced by settings or existing widgets selectable in Inspector.
  const referencedAccountIds = new Set<string>([
    ...Object.keys(snap.settings.accountSettings.preferences),
    ...groups.flatMap((g) => g.accountIDs),
  ]);
  const referencedGroupIds = new Set<string>();
  if (document) {
    for (const profile of document.profiles) {
      for (const screen of profile.screens) {
        for (const widget of screen.widgets) {
          if (widget.source.domain === "account") referencedAccountIds.add(widget.source.targetId);
          if (widget.source.domain === "accountGroup") referencedGroupIds.add(widget.source.targetId);
        }
      }
    }
  }
  for (const id of referencedAccountIds) {
    if (seenAccountIds.has(id)) continue;
    const pref = snap.settings.accountSettings.preferences[id];
    const name = missingAccountName(snap.settings, id);
    sources.push({
      domain: "account",
      targetId: id,
      label: `${name} (Offline)`,
      description: "Offline account",
      defaultIcon: mapAccountIconToLayoutIcon(pref?.icon, "user"),
      defaultSurfaceToken: pref?.color ?? "neutral",
      metrics: accountMetrics(null),
    });
  }
  for (const id of referencedGroupIds) {
    if (groupsById.has(id)) continue;
    sources.push({
      domain: "accountGroup",
      targetId: id,
      label: `Account group (${id})`,
      description: "Group not in current account settings",
      defaultIcon: "users",
      defaultSurfaceToken: "neutral",
      metrics: GROUP_LAYOUT_METRICS,
    });
  }

  // 4. Real Usage & Spend
  sources.push(
    {
      domain: "spend",
      targetId: "summary",
      label: "API Spend",
      description: "Estimated usage cost at API list prices",
      defaultIcon: "wallet",
      defaultSurfaceToken: "accent",
      metrics: [
        { id: "today", label: "Today" },
        { id: "week", label: "Last 7 days" },
        { id: "month", label: "Last 30 days" },
        { id: "all", label: "All time" },
      ],
    },
    {
      domain: "usage",
      targetId: "breakdown",
      label: "Usage Breakdown",
      description: "Token and cost share by provider",
      defaultIcon: "chart",
      defaultSurfaceToken: "neutral",
      metrics: [
        { id: "week", label: "Current period" },
        { id: "today", label: "Today" },
        { id: "month", label: "30 days" },
      ],
    },
  );
  templates.push(
    {
      id: "tpl-spend-summary",
      category: "Usage & Spend",
      kind: "spendSummary",
      title: "Spent",
      description: "Estimated API spend with trend bars",
      icon: "wallet",
      surfaceToken: "accent",
      source: { domain: "spend", targetId: "summary", scope: snap.period },
      defaultSize: { w: 12, h: 3 },
      tags: ["spend", "cost", "money", "chart", "accent"],
    },
    {
      id: "tpl-usage-breakdown",
      category: "Usage & Spend",
      kind: "usageBreakdown",
      title: "Usage Breakdown",
      description: "Live token and cost split across providers",
      icon: "chart",
      surfaceToken: "neutral",
      source: { domain: "usage", targetId: "breakdown", scope: snap.period },
      defaultSize: { w: 12, h: 2 },
      tags: ["usage", "tokens", "breakdown", "providers"],
    },
  );

  // 5. Native Windows System telemetry sources & Proxy integration slot
  sources.push(
    {
      domain: "system",
      targetId: "overview",
      label: "System Overview",
      description: "Live CPU, memory, and disk summary",
      defaultIcon: "cpu",
      defaultSurfaceToken: "neutral",
      metrics: [
        { id: "cpu,memory,disk", label: "CPU + Memory + Disk" },
        { id: "cpu,memory", label: "CPU + Memory" },
        { id: "memory,disk", label: "Memory + Disk" },
        { id: "cpu,memory,disk,network", label: "CPU + Memory + Disk + Network" },
      ],
    },
    {
      domain: "system",
      targetId: "disk",
      label: "Disk",
      description: "System drive free and used space",
      defaultIcon: "disk",
      defaultSurfaceToken: "mono",
      metrics: [
        { id: "free", label: "Free space" },
        { id: "used", label: "Used space %" },
      ],
    },
    {
      domain: "system",
      targetId: "cpu",
      label: "CPU",
      description: "Live processor load and sparkline",
      defaultIcon: "cpu",
      defaultSurfaceToken: "accent",
      metrics: [{ id: "utilization", label: "Utilization %" }],
    },
    {
      domain: "system",
      targetId: "memory",
      label: "Memory",
      description: "Physical RAM in use",
      defaultIcon: "memory",
      defaultSurfaceToken: "lavender",
      metrics: [{ id: "used", label: "In use" }],
    },
    {
      domain: "system",
      targetId: "battery",
      label: "Battery",
      description: "Charge, power state, and health where present",
      defaultIcon: "bolt",
      defaultSurfaceToken: "sky",
      metrics: [{ id: "charge", label: "Charge %" }],
    },
    {
      domain: "system",
      targetId: "network",
      label: "Network",
      description: "Live Ethernet and Wi-Fi throughput",
      defaultIcon: "network",
      defaultSurfaceToken: "coral",
      metrics: [{ id: "throughput", label: "Down & up rate" }],
    },
    {
      domain: "system",
      targetId: "apps",
      label: "Top Apps",
      description: "Busiest apps by memory (names only)",
      defaultIcon: "layers",
      defaultSurfaceToken: "neutral",
      metrics: [
        { id: "4", label: "Top 4 apps" },
        { id: "6", label: "Top 6 apps" },
        { id: "8", label: "Top 8 apps" },
      ],
    },
    {
      domain: "proxy",
      targetId: "local-router",
      label: "CLIProxyAPI",
      description:
        hostData?.resolveProxyStatus?.("local-router", "health")?.primaryLabel ??
        "Cached local CLIProxyAPI status",
      defaultIcon: "server",
      defaultSurfaceToken: "neutral",
      metrics: [
        { id: "health", label: "Health & status" },
        { id: "accounts", label: "Accounts" },
      ],
    },
    {
      domain: "tools",
      targetId: "quick-jump",
      label: "Quick Action",
      description: "Safe workspace shortcut tile",
      defaultIcon: "wrench",
      defaultSurfaceToken: "surface",
      metrics: [
        { id: "accounts", label: "Manage accounts" },
        { id: "themes", label: "Open Theme Studio" },
        { id: "shortcut", label: "Workspace shortcut" },
      ],
    },
  );
  templates.push(
    {
      id: "tpl-system-overview",
      category: "System & Proxy",
      kind: "resourceOverview",
      title: "System",
      description: "Live host CPU, memory, and disk summary",
      icon: "cpu",
      surfaceToken: "neutral",
      source: { domain: "system", targetId: "overview", scope: "cpu,memory,disk" },
      defaultSize: { w: 12, h: 2 },
      tags: ["system", "cpu", "memory", "disk", "dashboard"],
    },
    {
      id: "tpl-system-disk",
      category: "System & Proxy",
      kind: "resourceMetric",
      title: "Disk",
      description: "System drive free space and usage",
      icon: "disk",
      surfaceToken: "mono",
      source: { domain: "system", targetId: "disk", scope: "free" },
      defaultSize: { w: 12, h: 2 },
      tags: ["disk", "storage", "system"],
    },
    {
      id: "tpl-system-cpu",
      category: "System & Proxy",
      kind: "resourceMetric",
      title: "CPU",
      description: "Processor load with live sparkline",
      icon: "cpu",
      surfaceToken: "accent",
      source: { domain: "system", targetId: "cpu", scope: "utilization" },
      defaultSize: { w: 6, h: 2 },
      tags: ["cpu", "system"],
    },
    {
      id: "tpl-system-memory",
      category: "System & Proxy",
      kind: "resourceMetric",
      title: "Memory",
      description: "Physical RAM in use",
      icon: "memory",
      surfaceToken: "lavender",
      source: { domain: "system", targetId: "memory", scope: "used" },
      defaultSize: { w: 6, h: 2 },
      tags: ["memory", "ram", "system"],
    },
    {
      id: "tpl-system-battery",
      category: "System & Proxy",
      kind: "resourceMetric",
      title: "Battery",
      description: "Battery charge, time remaining, and health",
      icon: "bolt",
      surfaceToken: "sky",
      source: { domain: "system", targetId: "battery", scope: "charge" },
      defaultSize: { w: 6, h: 2 },
      tags: ["battery", "power", "system"],
    },
    {
      id: "tpl-system-network",
      category: "System & Proxy",
      kind: "resourceMetric",
      title: "Network",
      description: "Live download and upload throughput",
      icon: "network",
      surfaceToken: "coral",
      source: { domain: "system", targetId: "network", scope: "throughput" },
      defaultSize: { w: 6, h: 2 },
      tags: ["network", "bandwidth", "throughput", "system"],
    },
    {
      id: "tpl-system-apps",
      category: "System & Proxy",
      kind: "resourceOverview",
      title: "Using most memory",
      description: "Busiest apps by memory (names only)",
      icon: "layers",
      surfaceToken: "neutral",
      source: { domain: "system", targetId: "apps", scope: "4" },
      defaultSize: { w: 12, h: 3 },
      tags: ["apps", "processes", "memory", "system"],
    },
    {
      id: "tpl-proxy-status",
      category: "System & Proxy",
      kind: "proxyStatus",
      title: "CLIProxyAPI",
      description: "Cached local CLIProxyAPI status and account summary",
      icon: "server",
      surfaceToken: "neutral",
      source: { domain: "proxy", targetId: "local-router", scope: "health" },
      defaultSize: { w: 6, h: 2 },
      tags: ["proxy", "cliproxy", "cliproxyapi", "router"],
    },
    {
      id: "tpl-tool-accounts",
      category: "Tools & Custom",
      kind: "toolLauncher",
      title: "Manage accounts",
      description: "Open account and group settings",
      icon: "users",
      surfaceToken: "surface",
      source: { domain: "tools", targetId: "quick-jump", scope: "accounts" },
      defaultSize: { w: 6, h: 1 },
      tags: ["accounts", "groups", "settings", "shortcut"],
      defaultClickAction: { type: "openSettings", target: "accounts" },
    },
    {
      id: "tpl-tool-themes",
      category: "Tools & Custom",
      kind: "toolLauncher",
      title: "Theme Studio",
      description: "Open visual theme library and scoped editor",
      icon: "sparkles",
      surfaceToken: "surface",
      source: { domain: "tools", targetId: "quick-jump", scope: "themes" },
      defaultSize: { w: 6, h: 1 },
      tags: ["theme", "studio", "style", "shortcut"],
      defaultClickAction: { type: "openSettings", target: "themes" },
    },
    {
      id: "tpl-custom-card",
      category: "Tools & Custom",
      kind: "custom",
      title: "Custom Metric",
      description: "Flexible tile bound to any live Burn source",
      icon: "layers",
      surfaceToken: "raised",
      source: {
        domain: "provider",
        targetId: snap.connected[0] ?? "claude",
        scope: "highest",
      },
      defaultSize: { w: 6, h: 2 },
      tags: ["custom", "flexible", "tile"],
    },
  );

  // Keep accountsById referenced for live fallback lookups.
  void accountsById;

  return {
    sources,
    templates,
    surfaceTokens: DEFAULT_SURFACE_TOKEN_OPTIONS,
    icons: DEFAULT_ICON_OPTIONS,
    resolvePreviewDatum: (widget) => resolveLiveWidgetDatum(widget, hostData?.currentSnapshot?.() ?? snap, hostData),
  };
}

/**
 * Resolves live production data for fallback/custom widgets.
 * Never invents fake unsupported numbers for System or Proxy metrics.
 */
export function resolveLiveWidgetDatum(
  widget: LayoutWidget,
  snap: Snapshot,
  hostData?: PanelExternalDataProvider,
  now = Date.now(),
): WidgetSyntheticDatum {
  const { domain, targetId, scope } = widget.source;

  if (domain === "provider") {
    const provider = PROVIDERS.find((p) => p === targetId);
    if (!provider) {
      return { primaryValue: "--", primaryLabel: "Unknown provider", status: "normal" };
    }
    const state = snap.limits[provider];
    const limits = limitsOf(state);
    if (!snap.connected.includes(provider) || state?.state === "signedOut") {
      return { primaryValue: "--", primaryLabel: "Signed out", badge: "Offline", status: "normal" };
    }
    if (!limits) {
      return {
        primaryValue: "…",
        primaryLabel: state?.state === "failed" ? state.message : "Loading",
        status: "normal",
      };
    }
    const win =
      scope && scope !== "default" ? pickWindow(scope, limits) : cardWindow(snap, limits);
    if (!win) {
      return {
        primaryValue: "--",
        primaryLabel: "No limits reported",
        plan: limits.plan ?? undefined,
        status: "normal",
      };
    }
    const rem = remaining(win.percent);
    const resetText = reset(win.resetsAt, now);
    return {
      primaryValue: `${rem}%`,
      primaryLabel: `${win.label} left`,
      plan: limits.plan ?? undefined,
      badge: rem === 0 ? "Empty" : rem <= 20 ? "Low" : undefined,
      progress: rem,
      resetLabel: resetText ? `Resets ${resetText}` : undefined,
      status: rem === 0 ? "full" : rem <= 20 ? "warn" : "normal",
    };
  }

  if (domain === "account") {
    const account = accountViews(snap).find((a) => a.snapshot.account.id === targetId);
    if (!account) {
      return {
        primaryValue: "--",
        primaryLabel: missingAccountName(snap.settings, targetId),
        badge: "Offline",
        status: "normal",
      };
    }
    const limits = limitsOf(account.snapshot.state);
    const win =
      limits && scope && scope !== "account-default" ? pickWindow(scope, limits) : account.main;
    if (!win) {
      return {
        primaryValue: "--",
        primaryLabel: account.status,
        plan: account.plan ?? undefined,
        status: "normal",
      };
    }
    const rem = remaining(win.percent);
    const resetText = reset(win.resetsAt, now);
    return {
      primaryValue: `${rem}%`,
      primaryLabel: `${win.label} left`,
      secondaryValue: PROVIDER_NAME[account.snapshot.account.provider],
      plan: account.plan ?? undefined,
      badge: account.status !== "Connected" ? account.status : rem === 0 ? "Empty" : rem <= 20 ? "Low" : undefined,
      progress: rem,
      resetLabel: resetText ? `Resets ${resetText}` : undefined,
      status: rem === 0 ? "full" : rem <= 20 ? "warn" : "normal",
    };
  }

  if (domain === "accountGroup") {
    const group = snap.settings.accountSettings.groups.find((g) => g.id === targetId);
    if (!group) {
      return {
        primaryValue: "--",
        primaryLabel: "Account group unavailable",
        badge: "Missing",
        status: "normal",
      };
    }
    const members = resolveGroupMembers(snap, group);
    const avail = groupAvailability(members, now);
    const ratio = members.length > 0 ? Math.round((avail.ready / members.length) * 100) : 0;
    return {
      primaryValue: `${avail.ready}/${members.length}`,
      primaryLabel: "Available",
      secondaryValue: avail.atLimit ? `${avail.atLimit} at limit` : undefined,
      badge: avail.signedOut ? `${avail.signedOut} signed out` : undefined,
      progress: ratio,
      status: avail.ready === 0 && members.length > 0 ? "full" : "normal",
    };
  }

  if (domain === "spend") {
    if (!snap.hasUsage && snap.importPercent != null) {
      return {
        primaryValue: `${Math.round(snap.importPercent)}%`,
        primaryLabel: "Importing sessions",
        progress: snap.importPercent,
        status: "normal",
      };
    }
    if (!snap.usage) {
      return {
        primaryValue: "--",
        primaryLabel: snap.usageError ?? "No usage data",
        status: "normal",
      };
    }
    return {
      primaryValue: money(snap.usage.cost),
      primaryLabel: `${snap.period} est. API`,
      secondaryValue: `${tokens(snap.usage.tokens)} tokens`,
      sparkline: snap.usage.buckets.slice(-7).map((b) =>
        Object.values(b.cost).reduce((sum, v) => sum + (v ?? 0), 0),
      ),
      status: "normal",
    };
  }

  if (domain === "usage") {
    if (!snap.usage) {
      return {
        primaryValue: "--",
        primaryLabel: snap.usageError ?? "No usage data",
        status: "normal",
      };
    }
    const split = PROVIDERS.filter((p) => (snap.usage!.byProvider[p] ?? 0) > 0)
      .map((p) => `${PROVIDER_NAME[p]} ${money(snap.usage!.byProvider[p]!)}`)
      .join(" · ");
    return {
      primaryValue: tokens(snap.usage.tokens),
      primaryLabel: "Tokens",
      secondaryValue: split || money(snap.usage.cost),
      status: "normal",
    };
  }

  if (domain === "system") {
    const live = hostData?.resolveSystemMetric?.(targetId, scope);
    if (live) return live;
    return {
      primaryValue: "--",
      primaryLabel: "System telemetry unavailable",
      secondaryValue: "Waiting for provider",
      status: "normal",
    };
  }

  if (domain === "proxy") {
    const live = hostData?.resolveProxyStatus?.(targetId, scope);
    if (live) return live;
    return {
      primaryValue: "--",
      primaryLabel: "CLI Proxy not connected",
      secondaryValue: "Waiting for provider",
      status: "normal",
    };
  }

  return {
    primaryValue: scope === "accounts" ? "Accounts" : scope === "themes" ? "Themes" : "Open",
    primaryLabel: widget.title ?? "Quick action",
    status: "normal",
  };
}

/** Formats a safe plain-text summary of a widget's live data for the `copySummary` click action. */
export function summarizeWidgetForClipboard(
  widget: LayoutWidget,
  snap: Snapshot,
  hostData?: PanelExternalDataProvider,
): string {
  const title = friendlyWidgetLabel(widget, snap);
  const datum = resolveLiveWidgetDatum(widget, snap, hostData);
  const parts = [title, datum.primaryValue, datum.primaryLabel];
  if (datum.secondaryValue) parts.push(datum.secondaryValue);
  if (datum.resetLabel) parts.push(datum.resetLabel);
  return parts.filter(Boolean).join(" · ");
}

/**
 * Resolves the effective theme ID for `profile`, falling back to `appSelectedTheme` when
 * the profile does not specify an explicit `themeRef.themeId`.
 */
export function resolveProfileThemeId(
  profile: Pick<LayoutProfile, "themeRef">,
  appSelectedTheme: string | null,
): string | null {
  const refId = profile.themeRef?.themeId?.trim();
  if (!refId) return appSelectedTheme;
  if (refId === "default") return null;
  return refId;
}

/**
 * Creates the initial Burn Windows panel layout document from a live `Snapshot`:
 * - Migrates all legacy Windows settings without loss
 * - Includes real Dashboard, Usage, System, and Shelf screens
 * - Keeps Usage as the default active screen (or Shelf if legacy `settings.tab === "shelf"`)
 * - Projects actual #57 account groups & customized accounts onto Usage and Dashboard
 */
export function createInitialPanelDocument(snap: Snapshot): LayoutDocument {
  const legacy = snapshotFromLegacySettings(snap.settings, {
    connectedProviders: snap.connected,
    theme: { selected: snap.theme.selected },
  });
  // Convert legacy Windows settings first so every provider order, size, color, window, spend,
  // and Shelf setting is migrated faithfully.
  const base = convertLegacyLayout(legacy);
  const baseProfile = base.profiles[0];
  const usageScreen = baseProfile.screens.find((s) => s.id === "screen-usage")!;
  const shelfScreen = baseProfile.screens.find((s) => s.id === "screen-shelf")!;

  // Ensure the full SpendBlock (header, sum, split, chart, axis) fits cleanly at 304px width,
  // and paired 6-column provider cards stay 50/50 side-by-side on the 4-column compact viewport.
  for (const w of usageScreen.widgets) {
    if ((w.kind === "providerCard" || w.kind === "providerTile") && !w.constraints) {
      w.constraints = { minW: 2, minH: 1 };
    }
  }
  const usageSpend = usageScreen.widgets.find((w) => w.id === "w-usage-spend");
  if (usageSpend && usageSpend.frame.h < 3) {
    usageSpend.frame = { ...usageSpend.frame, h: 3 };
  }

  // Do not force a hardcoded profile themeRef on default profile unless the user chooses one,
  // so app theme picking stays authoritative by default.
  delete baseProfile.themeRef;

  const dashboardScreen = buildLiveDashboardScreen(snap);
  const systemScreen = buildLiveSystemScreen();

  // Order: Dashboard, Usage, System, Shelf; default active remains Usage (or Shelf from legacy tab).
  baseProfile.screens = [dashboardScreen, usageScreen, systemScreen, shelfScreen];
  baseProfile.activeScreenId = snap.settings.tab === "shelf" ? "screen-shelf" : "screen-usage";

  const normalized = normalizeLayoutDocument(base);
  return reconcileSnapshotWithDocument(normalized, snap);
}

function buildLiveDashboardScreen(snap: Snapshot): LayoutScreen {
  const accountUsage = usageAccountTiles(snap);
  const visibleProviders = snap.settings.providerOrder.filter(
    (p) =>
      snap.connected.includes(p) &&
      !snap.settings.panelHidden.includes(p) &&
      !accountUsage.replacedProviders.has(p),
  );
  const widgets: LayoutWidget[] = [];
  let cursorY = 0;

  // Real provider tiles in 2-up rows (full width if odd last item).
  for (let i = 0; i < visibleProviders.length; ) {
    const left = visibleProviders[i];
    const right = visibleProviders[i + 1];
    if (right) {
      widgets.push(makeDashboardProviderWidget(left, { x: 0, y: cursorY, w: 6, h: 2 }, snap));
      widgets.push(makeDashboardProviderWidget(right, { x: 6, y: cursorY, w: 6, h: 2 }, snap));
      i += 2;
    } else {
      widgets.push(makeDashboardProviderWidget(left, { x: 0, y: cursorY, w: 12, h: 2 }, snap));
      i += 1;
    }
    cursorY += 2;
  }

  // Real account group and individual account tiles from #57.
  for (const tile of accountUsage.tiles) {
    if (tile.kind === "group") {
      const h = defaultGroupRowHeight(tile.group, tile.members.length);
      widgets.push({
        id: canonicalGroupWidgetId(tile.group.id, "dashboard"),
        kind: "accountGroupSummary",
        title: tile.group.name.trim() || "Account group",
        source: { domain: "accountGroup", targetId: tile.group.id, scope: "group-default" },
        frame: { x: 0, y: cursorY, w: 12, h },
        hidden: false,
        locked: false,
      });
      cursorY += h;
    } else {
      widgets.push({
        id: canonicalAccountWidgetId(tile.account.snapshot.account.id, "dashboard"),
        kind: "accountCard",
        title: tile.account.name,
        source: {
          domain: "account",
          targetId: tile.account.snapshot.account.id,
          scope: "account-default",
        },
        frame: { x: 0, y: cursorY, w: 12, h: 2 },
        hidden: false,
        locked: false,
      });
      cursorY += 2;
    }
  }

  // Live system readings strip on Dashboard (mirrors Swift DashboardSystem).
  widgets.push({
    id: "w-dashboard-system",
    kind: "resourceOverview",
    title: "System",
    source: { domain: "system", targetId: "overview", scope: "cpu,memory,disk" },
    frame: { x: 0, y: cursorY, w: 12, h: 2 },
    constraints: { minW: 4, minH: 1 },
    hidden: false,
    locked: false,
    themeRef: { surfaceToken: "neutral" },
  });
  cursorY += 2;

  // Spend summary on Dashboard when spending is enabled.
  widgets.push({
    id: "w-dashboard-spend",
    kind: "spendSummary",
    title: "Spent",
    source: { domain: "spend", targetId: "summary", scope: snap.period },
    frame: { x: 0, y: cursorY, w: 12, h: 3 },
    hidden: !snap.settings.showsSpending,
    locked: false,
  });
  if (snap.settings.showsSpending) cursorY += 3;

  return packScreen({
    id: "screen-dashboard",
    name: "Dashboard",
    kind: "grid",
    builtInRole: "dashboard",
    icon: "grid",
    grid: { columns: LAYOUT_GRID_COLUMNS, packing: "vertical", rowUnit: "standard" },
    widgets,
    groups: [],
  });
}

function makeDashboardProviderWidget(
  provider: ProviderId,
  frame: { x: number; y: number; w: number; h: number },
  snap: Snapshot,
): LayoutWidget {
  return {
    id: `w-dashboard-provider-${provider}`,
    kind: "providerTile",
    title: PROVIDER_NAME[provider],
    source: {
      domain: "provider",
      targetId: provider,
      scope: snap.settings.cardWindows[provider] ?? cardWindowId(snap.settings, provider),
    },
    frame,
    constraints: { minW: 2, minH: 1 },
    hidden: false,
    locked: false,
    themeRef: { surfaceToken: snap.settings.cardColors[provider] ?? BRAND[provider] },
  };
}

function buildLiveSystemScreen(): LayoutScreen {
  return {
    id: "screen-system",
    name: "System",
    kind: "grid",
    builtInRole: "system",
    icon: "cpu",
    grid: { columns: LAYOUT_GRID_COLUMNS, packing: "vertical", rowUnit: "standard" },
    widgets: [
      {
        id: "w-system-disk",
        kind: "resourceMetric",
        title: "Disk",
        source: { domain: "system", targetId: "disk", scope: "free" },
        frame: { x: 0, y: 0, w: 12, h: 2 },
        constraints: { minW: 4, minH: 1 },
        hidden: false,
        locked: false,
        themeRef: { surfaceToken: "mono" },
      },
      {
        id: "w-system-cpu",
        kind: "resourceMetric",
        title: "CPU",
        source: { domain: "system", targetId: "cpu", scope: "utilization" },
        frame: { x: 0, y: 2, w: 6, h: 2 },
        constraints: { minW: 2, minH: 1 },
        hidden: false,
        locked: false,
        themeRef: { surfaceToken: "accent" },
      },
      {
        id: "w-system-memory",
        kind: "resourceMetric",
        title: "Memory",
        source: { domain: "system", targetId: "memory", scope: "used" },
        frame: { x: 6, y: 2, w: 6, h: 2 },
        constraints: { minW: 2, minH: 1 },
        hidden: false,
        locked: false,
        themeRef: { surfaceToken: "lavender" },
      },
      {
        id: "w-system-battery",
        kind: "resourceMetric",
        title: "Battery",
        source: { domain: "system", targetId: "battery", scope: "charge" },
        frame: { x: 0, y: 4, w: 6, h: 2 },
        constraints: { minW: 2, minH: 1 },
        hidden: false,
        locked: false,
        themeRef: { surfaceToken: "sky" },
      },
      {
        id: "w-system-network",
        kind: "resourceMetric",
        title: "Network",
        source: { domain: "system", targetId: "network", scope: "throughput" },
        frame: { x: 6, y: 4, w: 6, h: 2 },
        constraints: { minW: 2, minH: 1 },
        hidden: false,
        locked: false,
        themeRef: { surfaceToken: "coral" },
      },
      {
        id: "w-system-apps",
        kind: "resourceOverview",
        title: "Using most memory",
        source: { domain: "system", targetId: "apps", scope: "4" },
        frame: { x: 0, y: 6, w: 12, h: 3 },
        constraints: { minW: 4, minH: 2 },
        hidden: false,
        locked: false,
        themeRef: { surfaceToken: "neutral" },
      },
    ],
    groups: [],
  };
}

/**
 * Reconciles live `Snapshot` changes (account groups added/renamed/offline, shelf settings,
 * replaced local providers) into `document` without ever moving, resizing, or deleting user
 * widgets or disturbing duplicate widget IDs.
 */
export function reconcileSnapshotWithDocument(document: LayoutDocument, snap: Snapshot): LayoutDocument {
  const next = structuredClone(document);
  const accountUsage = usageAccountTiles(snap);
  let mutated = false;

  for (const profile of next.profiles) {
    // 1. Sync Shelf semantics with settings (never destroys custom Shelf screens).
    for (const screen of profile.screens) {
      if (screen.kind === "shelf" && screen.id === "screen-shelf" && screen.shelf) {
        if (screen.shelf.retentionDays !== snap.settings.shelfRetentionDays) {
          screen.shelf.retentionDays = Math.max(0, snap.settings.shelfRetentionDays);
          mutated = true;
        }
      }
    }

    // 2. Reconcile canonical Usage screen with #57 account tiles while preserving placements.
    const usage = profile.screens.find((s) => s.id === "screen-usage" && s.kind === "grid");
    if (usage) {
      let usageTouched = false;

      // Hide/restore canonical local provider cards replaced by account tiles.
      for (const widget of usage.widgets) {
        if (widget.source.domain !== "provider") continue;
        const provider = widget.source.targetId as ProviderId;
        if (widget.id !== `w-usage-provider-${provider}`) continue;

        const isReplaced = accountUsage.replacedProviders.has(provider);
        const wasReplaced = widget.options?.replacedByAccountTile === true;
        if (isReplaced && !widget.hidden) {
          widget.hidden = true;
          widget.options = { ...(widget.options ?? {}), replacedByAccountTile: true };
          usageTouched = true;
        } else if (!isReplaced && wasReplaced) {
          const { replacedByAccountTile: _removed, ...rest } = widget.options ?? {};
          widget.options = Object.keys(rest).length > 0 ? rest : undefined;
          widget.hidden = snap.settings.panelHidden.includes(provider);
          usageTouched = true;
        }
      }

      // Project any newly active account groups or standalone accounts that do not yet exist on Usage.
      // Existing widgets (even when renamed or offline) stay at their exact frame and ID.
      const spendWidget = usage.widgets.find((w) => w.id === "w-usage-spend");
      const insertYBase = spendWidget && !spendWidget.hidden ? spendWidget.frame.y : nextBottomY(usage.widgets);
      let insertY = insertYBase;
      let insertedHeight = 0;

      for (const tile of accountUsage.tiles) {
        if (tile.kind === "group") {
          const exists = usage.widgets.some(
            (w) => w.source.domain === "accountGroup" && w.source.targetId === tile.group.id,
          );
          if (!exists) {
            const h = defaultGroupRowHeight(tile.group, tile.members.length);
            usage.widgets.push({
              id: canonicalGroupWidgetId(tile.group.id, "usage"),
              kind: "accountGroupSummary",
              title: tile.group.name.trim() || "Account group",
              source: { domain: "accountGroup", targetId: tile.group.id, scope: "group-default" },
              frame: { x: 0, y: insertY, w: 12, h },
              hidden: false,
              locked: false,
            });
            insertY += h;
            insertedHeight += h;
            usageTouched = true;
          }
        } else {
          const accountId = tile.account.snapshot.account.id;
          const exists = usage.widgets.some(
            (w) => w.source.domain === "account" && w.source.targetId === accountId,
          );
          if (!exists) {
            usage.widgets.push({
              id: canonicalAccountWidgetId(accountId, "usage"),
              kind: "accountCard",
              title: tile.account.name,
              source: { domain: "account", targetId: accountId, scope: "account-default" },
              frame: { x: 0, y: insertY, w: 12, h: 2 },
              hidden: false,
              locked: false,
            });
            insertY += 2;
            insertedHeight += 2;
            usageTouched = true;
          }
        }
      }

      if (insertedHeight > 0 && spendWidget && !spendWidget.hidden) {
        spendWidget.frame = { ...spendWidget.frame, y: spendWidget.frame.y + insertedHeight };
      }

      if (usageTouched) {
        const packed = packScreen(usage);
        usage.widgets = packed.widgets;
        mutated = true;
      }
    }
  }

  return mutated ? next : document;
}

function nextBottomY(widgets: readonly LayoutWidget[]): number {
  let max = 0;
  for (const w of widgets) {
    if (!w.hidden) max = Math.max(max, w.frame.y + w.frame.h);
  }
  return max;
}

/**
 * Applies targeted user changes made inside `SettingsView` onto canonical original Usage/Shelf
 * widgets without disturbing duplicates, custom screens, or custom profiles.
 */
export function syncSettingsChangeToDocument(
  document: LayoutDocument,
  prev: Snapshot["settings"],
  next: Snapshot["settings"],
): LayoutDocument {
  const draft = structuredClone(document);
  let changed = false;

  for (const profile of draft.profiles) {
    const usage = profile.screens.find((s) => s.id === "screen-usage" && s.kind === "grid");
    if (usage) {
      let usageChanged = false;
      if (prev.showsSpending !== next.showsSpending) {
        const spend = usage.widgets.find((w) => w.id === "w-usage-spend");
        if (spend && spend.hidden === next.showsSpending) {
          spend.hidden = !next.showsSpending;
          usageChanged = true;
        }
      }

      for (const p of PROVIDERS) {
        const widget = usage.widgets.find((w) => w.id === `w-usage-provider-${p}`);
        if (!widget) continue;

        const prevHidden = prev.panelHidden.includes(p);
        const nextHidden = next.panelHidden.includes(p);
        if (prevHidden !== nextHidden && widget.options?.replacedByAccountTile !== true) {
          widget.hidden = nextHidden;
          usageChanged = true;
        }
        if (prev.cardColors[p] !== next.cardColors[p]) {
          const token = next.cardColors[p] ?? BRAND[p];
          widget.themeRef = { ...widget.themeRef, surfaceToken: token };
          usageChanged = true;
        }
        if (prev.cardWindows[p] !== next.cardWindows[p]) {
          widget.source = { ...widget.source, scope: next.cardWindows[p] ?? cardWindowId(next, p) };
          usageChanged = true;
        }
        const prevHiddenWins = JSON.stringify(prev.hiddenCardWindows[p] ?? []);
        const nextHiddenWins = JSON.stringify(next.hiddenCardWindows[p] ?? []);
        if (prevHiddenWins !== nextHiddenWins) {
          const nextOpts = { ...(widget.options ?? {}) };
          const list = next.hiddenCardWindows[p] ?? [];
          if (list.length > 0) nextOpts.hiddenWindows = [...list].sort();
          else delete nextOpts.hiddenWindows;
          widget.options = Object.keys(nextOpts).length > 0 ? nextOpts : undefined;
          usageChanged = true;
        }
      }

      if (usageChanged) {
        usage.widgets = packScreen(usage).widgets;
        changed = true;
      }
    }

    const shelf = profile.screens.find((s) => s.id === "screen-shelf" && s.kind === "shelf");
    if (shelf?.shelf) {
      if (prev.shelfExpanded !== next.shelfExpanded && shelf.shelf.expanded !== next.shelfExpanded) {
        shelf.shelf.expanded = next.shelfExpanded;
        changed = true;
      }
      if (prev.shelfRetentionDays !== next.shelfRetentionDays && shelf.shelf.retentionDays !== next.shelfRetentionDays) {
        shelf.shelf.retentionDays = Math.max(0, next.shelfRetentionDays);
        changed = true;
      }
    }
  }

  return changed ? draft : document;
}
