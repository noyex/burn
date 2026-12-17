import type { LayoutScreen, LayoutSourceDomain, LayoutWidget } from "../layoutEngine";
import {
  LAYOUT_ICON_IDS,
  type LayoutDataCatalog,
  type LayoutIconId,
  type LayoutSourceOption,
  type LayoutSurfaceToken,
  type WidgetLibraryCategory,
  type WidgetLibraryTemplate,
  type WidgetSyntheticDatum,
} from "./types";

export const DEFAULT_ICON_OPTIONS: readonly { id: LayoutIconId; label: string }[] = [
  { id: "gauge", label: "Gauge" },
  { id: "flame", label: "Burn" },
  { id: "wallet", label: "Spend" },
  { id: "users", label: "Group" },
  { id: "user", label: "Account" },
  { id: "cpu", label: "CPU" },
  { id: "memory", label: "Memory" },
  { id: "disk", label: "Disk" },
  { id: "server", label: "Proxy" },
  { id: "network", label: "Network" },
  { id: "chart", label: "Chart" },
  { id: "clock", label: "Timer" },
  { id: "bolt", label: "Action" },
  { id: "wrench", label: "Tools" },
  { id: "sparkles", label: "AI" },
  { id: "grid", label: "Grid" },
  { id: "layers", label: "Layers" },
  { id: "shelf", label: "Shelf" },
  { id: "star", label: "Star" },
  { id: "shield", label: "Shield" },
];

export const DEFAULT_SURFACE_TOKEN_OPTIONS: readonly {
  token: LayoutSurfaceToken;
  label: string;
  usesInkVar: boolean;
}[] = [
  { token: "coral", label: "Coral", usesInkVar: true },
  { token: "mono", label: "Mono", usesInkVar: true },
  { token: "lavender", label: "Lavender", usesInkVar: true },
  { token: "sky", label: "Sky", usesInkVar: true },
  { token: "accent", label: "Accent", usesInkVar: true },
  { token: "neutral", label: "Neutral", usesInkVar: false },
  { token: "surface", label: "Surface", usesInkVar: false },
  { token: "raised", label: "Raised", usesInkVar: false },
];

export const DEFAULT_SOURCES: readonly LayoutSourceOption[] = [
  {
    domain: "provider",
    targetId: "claude",
    label: "Claude",
    description: "Anthropic Claude subscription limits",
    defaultIcon: "sparkles",
    defaultSurfaceToken: "coral",
    metrics: [
      { id: "5h", label: "5-hour window" },
      { id: "week", label: "Weekly window" },
      { id: "highest", label: "Closest to limit" },
    ],
  },
  {
    domain: "provider",
    targetId: "codex",
    label: "Codex",
    description: "OpenAI Codex subscription limits",
    defaultIcon: "bolt",
    defaultSurfaceToken: "mono",
    metrics: [
      { id: "highest", label: "Closest to limit" },
      { id: "5h", label: "5-hour window" },
      { id: "month", label: "Monthly window" },
    ],
  },
  {
    domain: "provider",
    targetId: "cursor",
    label: "Cursor",
    description: "Cursor Pro and API quota",
    defaultIcon: "gauge",
    defaultSurfaceToken: "lavender",
    metrics: [
      { id: "total", label: "Monthly total" },
      { id: "api", label: "API credits" },
      { id: "highest", label: "Closest to limit" },
    ],
  },
  {
    domain: "provider",
    targetId: "antigravity",
    label: "Antigravity",
    description: "Antigravity model quota",
    defaultIcon: "flame",
    defaultSurfaceToken: "sky",
    metrics: [
      { id: "5h", label: "5-hour window" },
      { id: "week", label: "Weekly window" },
      { id: "highest", label: "Closest to limit" },
    ],
  },
  {
    domain: "account",
    targetId: "claude-work",
    label: "Claude (Work)",
    description: "Work team account quota",
    defaultIcon: "user",
    defaultSurfaceToken: "coral",
    metrics: [
      { id: "5h", label: "5-hour window" },
      { id: "week", label: "Weekly window" },
    ],
  },
  {
    domain: "account",
    targetId: "codex-personal",
    label: "Codex (Personal)",
    description: "Personal Codex seat",
    defaultIcon: "user",
    defaultSurfaceToken: "mono",
    metrics: [
      { id: "month", label: "Monthly quota" },
      { id: "5h", label: "5-hour window" },
    ],
  },
  {
    domain: "accountGroup",
    targetId: "all-coding",
    label: "Coding Accounts",
    description: "Combined pool across coding accounts",
    defaultIcon: "users",
    defaultSurfaceToken: "surface",
    metrics: [
      { id: "headroom", label: "Combined headroom" },
      { id: "lowest", label: "Lowest remaining" },
      { id: "active", label: "Active seats" },
    ],
  },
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
    description: "Token and cost distribution by provider",
    defaultIcon: "chart",
    defaultSurfaceToken: "neutral",
    metrics: [
      { id: "week", label: "7-day tokens" },
      { id: "today", label: "Today tokens" },
      { id: "month", label: "30-day tokens" },
    ],
  },
  {
    domain: "proxy",
    targetId: "local-router",
    label: "CLI Proxy",
    description: "Local proxy latency and routing health",
    defaultIcon: "server",
    defaultSurfaceToken: "neutral",
    metrics: [
      { id: "health", label: "Health & latency" },
      { id: "requests", label: "Requests / min" },
      { id: "failover", label: "Failover status" },
    ],
  },
  {
    domain: "system",
    targetId: "overview",
    label: "System Overview",
    description: "CPU, memory, and disk summary",
    defaultIcon: "cpu",
    defaultSurfaceToken: "neutral",
    metrics: [
      { id: "cpu,memory,disk", label: "CPU + Memory + Disk" },
      { id: "cpu,memory", label: "CPU + Memory" },
    ],
  },
  {
    domain: "system",
    targetId: "cpu",
    label: "CPU",
    description: "Processor load",
    defaultIcon: "cpu",
    defaultSurfaceToken: "neutral",
    metrics: [
      { id: "utilization", label: "Utilization %" },
      { id: "load", label: "Load average" },
    ],
  },
  {
    domain: "system",
    targetId: "memory",
    label: "Memory",
    description: "RAM pressure and allocation",
    defaultIcon: "memory",
    defaultSurfaceToken: "neutral",
    metrics: [
      { id: "used", label: "Used RAM %" },
      { id: "pressure", label: "Memory pressure" },
    ],
  },
  {
    domain: "system",
    targetId: "disk",
    label: "Disk",
    description: "Primary volume storage",
    defaultIcon: "disk",
    defaultSurfaceToken: "neutral",
    metrics: [
      { id: "used", label: "Used space %" },
      { id: "free", label: "Free capacity" },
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
      { id: "shortcut", label: "Workspace shortcut" },
      { id: "sync", label: "Sync trigger" },
    ],
  },
];

export const DEFAULT_WIDGET_TEMPLATES: readonly WidgetLibraryTemplate[] = [
  {
    id: "tpl-provider-claude",
    category: "Providers",
    kind: "providerCard",
    title: "Claude",
    description: "Live 5h and weekly quota card for Claude",
    icon: "sparkles",
    surfaceToken: "coral",
    source: { domain: "provider", targetId: "claude", scope: "5h" },
    defaultSize: { w: 6, h: 2 },
    tags: ["provider", "claude", "anthropic", "limit", "quota"],
  },
  {
    id: "tpl-provider-codex",
    category: "Providers",
    kind: "providerCard",
    title: "Codex",
    description: "OpenAI Codex remaining capacity card",
    icon: "bolt",
    surfaceToken: "mono",
    source: { domain: "provider", targetId: "codex", scope: "highest" },
    defaultSize: { w: 6, h: 2 },
    tags: ["provider", "codex", "openai", "limit"],
  },
  {
    id: "tpl-provider-cursor",
    category: "Providers",
    kind: "providerCard",
    title: "Cursor",
    description: "Cursor monthly and API limit card",
    icon: "gauge",
    surfaceToken: "lavender",
    source: { domain: "provider", targetId: "cursor", scope: "total" },
    defaultSize: { w: 6, h: 2 },
    tags: ["provider", "cursor", "pro", "limit"],
  },
  {
    id: "tpl-provider-antigravity",
    category: "Providers",
    kind: "providerCard",
    title: "Antigravity",
    description: "Antigravity model window tracker",
    icon: "flame",
    surfaceToken: "sky",
    source: { domain: "provider", targetId: "antigravity", scope: "5h" },
    defaultSize: { w: 6, h: 2 },
    tags: ["provider", "antigravity", "gemini", "quota"],
  },
  {
    id: "tpl-account-card",
    category: "Accounts",
    kind: "accountCard",
    title: "Account Seat",
    description: "Single account quota with plan and reset window",
    icon: "user",
    surfaceToken: "coral",
    source: { domain: "account", targetId: "claude-work", scope: "5h" },
    defaultSize: { w: 6, h: 2 },
    tags: ["account", "seat", "work", "multi-account"],
  },
  {
    id: "tpl-account-group",
    category: "Accounts",
    kind: "accountGroupSummary",
    title: "Account Pool",
    description: "Combined headroom across linked coding accounts",
    icon: "users",
    surfaceToken: "surface",
    source: { domain: "accountGroup", targetId: "all-coding", scope: "headroom" },
    defaultSize: { w: 12, h: 2 },
    tags: ["accounts", "group", "pool", "team", "summary"],
  },
  {
    id: "tpl-spend-summary",
    category: "Usage & Spend",
    kind: "spendSummary",
    title: "Spent",
    description: "Estimated API spend with trend bars",
    icon: "wallet",
    surfaceToken: "accent",
    source: { domain: "spend", targetId: "summary", scope: "week" },
    defaultSize: { w: 12, h: 2 },
    tags: ["spend", "cost", "money", "chart", "accent"],
  },
  {
    id: "tpl-usage-breakdown",
    category: "Usage & Spend",
    kind: "usageBreakdown",
    title: "Usage Breakdown",
    description: "Token volume and share across providers",
    icon: "chart",
    surfaceToken: "neutral",
    source: { domain: "usage", targetId: "breakdown", scope: "week" },
    defaultSize: { w: 12, h: 3 },
    tags: ["usage", "tokens", "breakdown", "analytics"],
  },
  {
    id: "tpl-proxy-status",
    category: "System & Proxy",
    kind: "proxyStatus",
    title: "CLI Proxy",
    description: "Local router health, latency, and active backend",
    icon: "server",
    surfaceToken: "neutral",
    source: { domain: "proxy", targetId: "local-router", scope: "health" },
    defaultSize: { w: 6, h: 2 },
    tags: ["proxy", "router", "latency", "health"],
  },
  {
    id: "tpl-system-overview",
    category: "System & Proxy",
    kind: "resourceOverview",
    title: "System",
    description: "Compact CPU, memory, and disk overview",
    icon: "cpu",
    surfaceToken: "neutral",
    source: { domain: "system", targetId: "overview", scope: "cpu,memory,disk" },
    defaultSize: { w: 12, h: 2 },
    tags: ["system", "cpu", "memory", "disk", "hardware"],
  },
  {
    id: "tpl-system-cpu",
    category: "System & Proxy",
    kind: "resourceMetric",
    title: "CPU",
    description: "Processor utilization tile",
    icon: "cpu",
    surfaceToken: "neutral",
    source: { domain: "system", targetId: "cpu", scope: "utilization" },
    defaultSize: { w: 4, h: 2 },
    tags: ["cpu", "processor", "system", "metric"],
  },
  {
    id: "tpl-system-memory",
    category: "System & Proxy",
    kind: "resourceMetric",
    title: "Memory",
    description: "Active RAM utilization tile",
    icon: "memory",
    surfaceToken: "neutral",
    source: { domain: "system", targetId: "memory", scope: "used" },
    defaultSize: { w: 4, h: 2 },
    tags: ["memory", "ram", "system", "metric"],
  },
  {
    id: "tpl-system-disk",
    category: "System & Proxy",
    kind: "resourceMetric",
    title: "Disk",
    description: "Storage headroom tile",
    icon: "disk",
    surfaceToken: "neutral",
    source: { domain: "system", targetId: "disk", scope: "used" },
    defaultSize: { w: 4, h: 2 },
    tags: ["disk", "storage", "system", "metric"],
  },
  {
    id: "tpl-tool-shortcut",
    category: "Tools & Custom",
    kind: "toolLauncher",
    title: "Quick Sync",
    description: "One-tap safe workspace action tile",
    icon: "wrench",
    surfaceToken: "surface",
    source: { domain: "tools", targetId: "quick-jump", scope: "sync" },
    defaultSize: { w: 4, h: 1 },
    tags: ["tool", "shortcut", "action", "sync"],
    defaultClickAction: { type: "refreshSource" },
  },
  {
    id: "tpl-custom-card",
    category: "Tools & Custom",
    kind: "custom",
    title: "Custom Metric",
    description: "Flexible tile you can bind to any source and metric",
    icon: "layers",
    surfaceToken: "raised",
    source: { domain: "provider", targetId: "claude", scope: "5h" },
    defaultSize: { w: 6, h: 2 },
    tags: ["custom", "flexible", "blank", "tile"],
  },
];

/** Synthetic data for standalone preview and fallback rendering (never reads live user credentials). */
export function resolveSyntheticWidgetDatum(widget: LayoutWidget): WidgetSyntheticDatum {
  const { domain, targetId, scope } = widget.source;

  if (domain === "provider") {
    switch (targetId) {
      case "claude":
        return scope === "week"
          ? {
              primaryValue: "19%",
              primaryLabel: "Week left",
              secondaryValue: "51% 5h",
              plan: "Max 5x",
              badge: "Low",
              progress: 19,
              resetLabel: "Resets in 5h 15m",
              sparkline: [68, 62, 55, 48, 39, 28, 19],
              status: "warn",
            }
          : {
              primaryValue: "51%",
              primaryLabel: "5h left",
              secondaryValue: "19% week",
              plan: "Max 5x",
              progress: 51,
              resetLabel: "Resets in 4h 15m",
              sparkline: [88, 82, 74, 69, 61, 56, 51],
              status: "normal",
            };
      case "codex":
        return {
          primaryValue: "88%",
          primaryLabel: scope === "5h" ? "5h left" : "Month left",
          secondaryValue: "42 req/h",
          plan: "Plus",
          progress: 88,
          resetLabel: "Resets in 3d 2h",
          sparkline: [96, 95, 94, 92, 90, 89, 88],
          status: "normal",
        };
      case "cursor":
        return {
          primaryValue: "74%",
          primaryLabel: scope === "api" ? "API credits" : "Month left",
          secondaryValue: "370 / 500",
          plan: "Pro",
          progress: 74,
          resetLabel: "Resets in 11d",
          sparkline: [94, 90, 85, 82, 79, 76, 74],
          status: "normal",
        };
      case "antigravity":
        return {
          primaryValue: "64%",
          primaryLabel: scope === "week" ? "Week left" : "5h left",
          secondaryValue: "Gemini 4",
          plan: "Team",
          progress: 64,
          resetLabel: "Resets in 2h 40m",
          sparkline: [91, 86, 80, 75, 71, 67, 64],
          status: "normal",
        };
      default:
        return {
          primaryValue: "72%",
          primaryLabel: scope ?? "Remaining",
          progress: 72,
          resetLabel: "Resets in 6h",
          status: "normal",
        };
    }
  }

  if (domain === "account") {
    return targetId.includes("codex")
      ? {
          primaryValue: "91%",
          primaryLabel: "Seat quota",
          secondaryValue: "Personal",
          plan: "Synced",
          progress: 91,
          resetLabel: "Resets in 9d",
          status: "normal",
        }
      : {
          primaryValue: "44%",
          primaryLabel: "Seat quota",
          secondaryValue: "Work org",
          plan: "Active",
          progress: 44,
          resetLabel: "Resets in 3h 20m",
          status: "normal",
        };
  }

  if (domain === "accountGroup") {
    return {
      primaryValue: "68%",
      primaryLabel: scope === "active" ? "3 active seats" : "Pool headroom",
      secondaryValue: "3 accounts · 0 blocked",
      badge: "Healthy",
      progress: 68,
      resetLabel: "Next reset 2h 40m",
      sparkline: [78, 76, 73, 72, 70, 69, 68],
      status: "normal",
    };
  }

  if (domain === "spend") {
    const map: Record<string, { value: string; label: string; sub: string; bars: number[] }> = {
      today: { value: "$18.40", label: "Today", sub: "4.1M tokens", bars: [12, 24, 38, 29, 51, 44, 62] },
      week: { value: "$142.80", label: "7D est. API", sub: "31.4M tokens", bars: [55, 22, 40, 26, 30, 88, 61] },
      month: { value: "$496.20", label: "30D est. API", sub: "109M tokens", bars: [45, 58, 49, 71, 64, 83, 76] },
      all: { value: "$1.84k", label: "All time", sub: "404M tokens", bars: [25, 39, 52, 60, 74, 85, 92] },
    };
    const pick = map[scope ?? "week"] ?? map.week;
    return {
      primaryValue: pick.value,
      primaryLabel: pick.label,
      secondaryValue: pick.sub,
      progress: 64,
      sparkline: pick.bars,
      status: "normal",
    };
  }

  if (domain === "usage") {
    return {
      primaryValue: "31.4M",
      primaryLabel: scope === "today" ? "Today tokens" : "7D tokens",
      secondaryValue: "Claude 62% · Codex 24% · Cursor 14%",
      progress: 62,
      sparkline: [32, 48, 44, 65, 58, 79, 70],
      status: "normal",
    };
  }

  if (domain === "proxy") {
    return {
      primaryValue: "24 ms",
      primaryLabel: scope === "requests" ? "18 req/min" : "Proxy healthy",
      secondaryValue: "localhost · 3 routes",
      badge: "Online",
      progress: 94,
      sparkline: [28, 26, 25, 29, 23, 22, 24],
      status: "normal",
    };
  }

  if (domain === "system") {
    if (targetId === "cpu") {
      return { primaryValue: "34%", primaryLabel: "CPU load", secondaryValue: "12 cores", progress: 34, sparkline: [22, 31, 40, 36, 29, 38, 34] };
    }
    if (targetId === "memory") {
      return { primaryValue: "61%", primaryLabel: "Memory", secondaryValue: "19.5 / 32 GB", progress: 61, sparkline: [55, 57, 58, 60, 62, 61, 61] };
    }
    if (targetId === "disk") {
      return { primaryValue: "48%", primaryLabel: "Disk used", secondaryValue: "520 GB free", progress: 48 };
    }
    return {
      primaryValue: "34%",
      primaryLabel: "CPU · 61% RAM · 48% Disk",
      secondaryValue: "All nominal",
      progress: 52,
      sparkline: [38, 42, 45, 41, 49, 46, 44],
    };
  }

  return {
    primaryValue: "Ready",
    primaryLabel: scope ?? "Action",
    secondaryValue: "Click to run",
    status: "normal",
  };
}

export function createDefaultDataCatalog(): LayoutDataCatalog {
  return {
    sources: DEFAULT_SOURCES,
    templates: DEFAULT_WIDGET_TEMPLATES,
    surfaceTokens: DEFAULT_SURFACE_TOKEN_OPTIONS,
    icons: DEFAULT_ICON_OPTIONS,
    resolvePreviewDatum: resolveSyntheticWidgetDatum,
  };
}

export function findSourceOption(
  catalog: LayoutDataCatalog,
  domain: LayoutSourceDomain,
  targetId: string,
): LayoutSourceOption | undefined {
  return catalog.sources.find((s) => s.domain === domain && s.targetId === targetId);
}

export function filterWidgetTemplates(
  templates: readonly WidgetLibraryTemplate[],
  query: string,
  category: WidgetLibraryCategory | "All",
): WidgetLibraryTemplate[] {
  const needle = query.trim().toLowerCase();
  return templates.filter((tpl) => {
    if (category !== "All" && tpl.category !== category) return false;
    if (needle.length === 0) return true;
    const haystack = [
      tpl.title,
      tpl.description,
      tpl.category,
      tpl.kind,
      tpl.source.domain,
      tpl.source.targetId,
      ...tpl.tags,
    ]
      .join(" ")
      .toLowerCase();
    return haystack.includes(needle);
  });
}

const KNOWN_ICON_SET = new Set<string>(LAYOUT_ICON_IDS);

/** Maps portable screen icon identifiers (including macOS SF Symbol names from legacy conversion) to built-in SVG glyphs. */
export function resolveScreenIcon(screen: Pick<LayoutScreen, "icon" | "kind" | "builtInRole">): LayoutIconId {
  if (screen.kind === "shelf" || screen.builtInRole === "shelf") return "shelf";
  if (screen.icon) {
    if (KNOWN_ICON_SET.has(screen.icon)) return screen.icon as LayoutIconId;
    if (screen.icon.includes("gauge")) return "gauge";
    if (screen.icon.includes("photo") || screen.icon.includes("stack")) return "shelf";
    if (screen.icon.includes("cpu")) return "cpu";
    if (screen.icon.includes("grid")) return "grid";
  }
  if (screen.builtInRole === "usage") return "gauge";
  if (screen.builtInRole === "system") return "cpu";
  return "grid";
}
