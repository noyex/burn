import {
  LAYOUT_GRID_COLUMNS,
  LAYOUT_SCHEMA_VERSION,
  type LayoutDocument,
  type LayoutFrame,
  type LayoutOptionValue,
  type LayoutProfile,
  type LayoutScreen,
  type LayoutWidget,
  type LayoutWidgetKind,
} from "./document";
import { normalizeLayoutDocument, normalizeShelf } from "./engine";
import type { ProviderId, Settings, ThemeState } from "../types";

export type LegacyLayoutPlatform = "macos" | "windows";

export interface LegacyLayoutSnapshot {
  platform: LegacyLayoutPlatform;
  providerOrder: string[];
  connectedProviders?: string[];
  panelHidden: string[];
  dashboardHiddenStats: string[];
  panelLayout: string;
  panelOrder: string;
  cardSizes: Record<string, string>;
  cardColors: Record<string, string>;
  cardWindows: Record<string, string>;
  hiddenCardWindows: Record<string, string[]>;
  showsSpending: boolean;
  shelfExpanded: boolean;
  shelfRetentionDays: number;
  activeTab: string;
  selectedThemeId?: string;
}

const KNOWN_PROVIDERS = ["claude", "codex", "cursor", "antigravity"] as const;
const KNOWN_STATS = ["cpu", "memory", "disk"] as const;

export function createLegacyLayoutSnapshot(
  partial: Partial<LegacyLayoutSnapshot> = {},
): LegacyLayoutSnapshot {
  const platform: LegacyLayoutPlatform = partial.platform ?? "windows";
  const snapshot: LegacyLayoutSnapshot = {
    platform,
    providerOrder: partial.providerOrder ?? [...KNOWN_PROVIDERS],
    panelHidden: partial.panelHidden ?? [],
    dashboardHiddenStats: partial.dashboardHiddenStats ?? [],
    panelLayout: partial.panelLayout ?? "custom",
    panelOrder: partial.panelOrder ?? "manual",
    cardSizes: partial.cardSizes ?? {},
    cardColors: partial.cardColors ?? {},
    cardWindows: partial.cardWindows ?? {},
    hiddenCardWindows: partial.hiddenCardWindows ?? {},
    showsSpending: partial.showsSpending ?? true,
    shelfExpanded: partial.shelfExpanded ?? false,
    shelfRetentionDays: partial.shelfRetentionDays ?? 7,
    activeTab: partial.activeTab ?? (platform === "macos" ? "dashboard" : "usage"),
  };
  if (partial.connectedProviders !== undefined) {
    snapshot.connectedProviders = [...partial.connectedProviders];
  }
  if (partial.selectedThemeId !== undefined) {
    snapshot.selectedThemeId = partial.selectedThemeId;
  }
  return snapshot;
}

/** Captures a `LegacyLayoutSnapshot` from current Windows UI `Settings` without modifying `types.ts`. */
export function snapshotFromLegacySettings(
  settings: Settings,
  options?: { connectedProviders?: ProviderId[]; theme?: Pick<ThemeState, "selected"> },
): LegacyLayoutSnapshot {
  const cardSizes: Record<string, string> = {};
  for (const [k, v] of Object.entries(settings.cardSizes)) {
    if (v !== undefined) cardSizes[k] = v;
  }
  const cardColors: Record<string, string> = {};
  for (const [k, v] of Object.entries(settings.cardColors)) {
    if (v !== undefined) cardColors[k] = v;
  }
  const cardWindows: Record<string, string> = {};
  for (const [k, v] of Object.entries(settings.cardWindows)) {
    if (v !== undefined) cardWindows[k] = v;
  }
  const hiddenCardWindows: Record<string, string[]> = {};
  for (const [k, v] of Object.entries(settings.hiddenCardWindows)) {
    if (v !== undefined && v.length > 0) hiddenCardWindows[k] = [...v].sort();
  }

  return createLegacyLayoutSnapshot({
    platform: "windows",
    providerOrder: [...settings.providerOrder],
    connectedProviders: options?.connectedProviders ? [...options.connectedProviders] : undefined,
    panelHidden: [...settings.panelHidden],
    dashboardHiddenStats: [],
    panelLayout: settings.panelLayout,
    panelOrder: settings.panelOrder,
    cardSizes,
    cardColors,
    cardWindows,
    hiddenCardWindows,
    showsSpending: settings.showsSpending,
    shelfExpanded: settings.shelfExpanded,
    shelfRetentionDays: settings.shelfRetentionDays,
    activeTab: settings.tab,
    selectedThemeId: options?.theme?.selected ?? undefined,
  });
}

export function createDefaultLayoutDocument(platform: LegacyLayoutPlatform = "windows"): LayoutDocument {
  return convertLegacyLayout(createLegacyLayoutSnapshot({ platform }));
}

export function convertLegacyLayout(snapshot: LegacyLayoutSnapshot): LayoutDocument {
  const orderedProviders = repairProviderOrder(snapshot.providerOrder);
  const activeProviders =
    snapshot.connectedProviders !== undefined
      ? orderedProviders.filter((p) => snapshot.connectedProviders!.includes(p))
      : orderedProviders;

  const hiddenSet = new Set(snapshot.panelHidden);
  const visibleProviders = activeProviders.filter((p) => !hiddenSet.has(p));
  const hiddenProviders = activeProviders.filter((p) => hiddenSet.has(p));

  const screens: LayoutScreen[] = [];

  if (snapshot.platform === "macos") {
    screens.push(buildDashboardScreen(visibleProviders, hiddenProviders, snapshot));
  }

  screens.push(buildUsageScreen(visibleProviders, hiddenProviders, snapshot));

  if (snapshot.platform === "macos") {
    screens.push(buildSystemScreen());
  }

  screens.push(buildShelfScreen(snapshot));

  const activeScreenId = screenIdForLegacyTab(snapshot.activeTab, screens);
  const trimmedTheme = snapshot.selectedThemeId?.trim();

  const profile: LayoutProfile = {
    id: "profile-default",
    name: "Default",
    activeScreenId,
    screens,
  };
  if (trimmedTheme && trimmedTheme.length > 0) {
    profile.themeRef = { themeId: trimmedTheme };
  }

  return normalizeLayoutDocument({
    schemaVersion: LAYOUT_SCHEMA_VERSION,
    documentId: `layout-${snapshot.platform}-default`,
    activeProfileId: profile.id,
    profiles: [profile],
  });
}

function buildDashboardScreen(
  visibleProviders: string[],
  hiddenProviders: string[],
  snapshot: LegacyLayoutSnapshot,
): LayoutScreen {
  const widgets: LayoutWidget[] = [];
  let cursorY = 0;

  let idx = 0;
  while (idx < visibleProviders.length) {
    const remainingCount = visibleProviders.length - idx;
    if (remainingCount === 1) {
      const provider = visibleProviders[idx];
      widgets.push(
        makeProviderWidget(
          `w-dashboard-provider-${provider}`,
          "providerTile",
          provider,
          { x: 0, y: cursorY, w: 12, h: 2 },
          false,
          undefined,
          snapshot,
        ),
      );
      cursorY += 2;
      idx += 1;
    } else {
      const left = visibleProviders[idx];
      const right = visibleProviders[idx + 1];
      widgets.push(
        makeProviderWidget(
          `w-dashboard-provider-${left}`,
          "providerTile",
          left,
          { x: 0, y: cursorY, w: 6, h: 2 },
          false,
          undefined,
          snapshot,
        ),
      );
      widgets.push(
        makeProviderWidget(
          `w-dashboard-provider-${right}`,
          "providerTile",
          right,
          { x: 6, y: cursorY, w: 6, h: 2 },
          false,
          undefined,
          snapshot,
        ),
      );
      cursorY += 2;
      idx += 2;
    }
  }

  const hiddenStatsSet = new Set(snapshot.dashboardHiddenStats);
  const visibleStats = KNOWN_STATS.filter((stat) => !hiddenStatsSet.has(stat));
  const systemWidget: LayoutWidget = {
    id: "w-dashboard-system",
    kind: "resourceOverview",
    title: "System",
    source: {
      domain: "system",
      targetId: "overview",
      ...(visibleStats.length > 0 ? { scope: visibleStats.join(",") } : {}),
    },
    frame: { x: 0, y: cursorY, w: 12, h: 2 },
    hidden: visibleStats.length === 0,
    locked: false,
    ...(visibleStats.length > 0 ? { options: { stats: [...visibleStats] } } : {}),
  };
  widgets.push(systemWidget);
  if (visibleStats.length > 0) cursorY += 2;

  let hiddenY = cursorY;
  hiddenProviders.forEach((provider, offset) => {
    const col = (offset % 2) * 6;
    widgets.push(
      makeProviderWidget(
        `w-dashboard-provider-${provider}`,
        "providerTile",
        provider,
        { x: col, y: hiddenY, w: 6, h: 2 },
        true,
        undefined,
        snapshot,
      ),
    );
    if (offset % 2 === 1) hiddenY += 2;
  });

  return {
    id: "screen-dashboard",
    name: "Dashboard",
    kind: "grid",
    builtInRole: "dashboard",
    icon: "square.grid.2x2",
    grid: { columns: LAYOUT_GRID_COLUMNS, packing: "vertical", rowUnit: "standard" },
    widgets,
    groups: [],
  };
}

function buildUsageScreen(
  visibleProviders: string[],
  hiddenProviders: string[],
  snapshot: LegacyLayoutSnapshot,
): LayoutScreen {
  const sizeMap = resolveLegacySizes(snapshot.panelLayout, visibleProviders, snapshot.cardSizes);

  const rows: string[][] = [];
  for (const provider of visibleProviders) {
    const last = rows[rows.length - 1];
    if (sizeMap.get(provider) === "m" && last && last.length === 1 && sizeMap.get(last[0]) === "m") {
      last.push(provider);
    } else {
      rows.push([provider]);
    }
  }

  const widgets: LayoutWidget[] = [];
  let cursorY = 0;

  for (const row of rows) {
    if (row.length === 2) {
      widgets.push(
        makeProviderWidget(
          `w-usage-provider-${row[0]}`,
          "providerCard",
          row[0],
          { x: 0, y: cursorY, w: 6, h: 2 },
          false,
          "m",
          snapshot,
        ),
      );
      widgets.push(
        makeProviderWidget(
          `w-usage-provider-${row[1]}`,
          "providerCard",
          row[1],
          { x: 6, y: cursorY, w: 6, h: 2 },
          false,
          "m",
          snapshot,
        ),
      );
      cursorY += 2;
    } else if (row.length === 1) {
      const provider = row[0];
      const legacySize = sizeMap.get(provider) ?? "m";
      const dims = frameDimensionsForLegacySize(legacySize);
      widgets.push(
        makeProviderWidget(
          `w-usage-provider-${provider}`,
          "providerCard",
          provider,
          { x: 0, y: cursorY, w: dims.w, h: dims.h },
          false,
          legacySize,
          snapshot,
        ),
      );
      cursorY += dims.h;
    }
  }

  widgets.push({
    id: "w-usage-spend",
    kind: "spendSummary",
    title: "Spend",
    source: { domain: "spend", targetId: "summary", scope: "today" },
    frame: { x: 0, y: cursorY, w: 12, h: 2 },
    hidden: !snapshot.showsSpending,
    locked: false,
  });
  if (snapshot.showsSpending) cursorY += 2;

  let hiddenY = cursorY;
  for (const provider of hiddenProviders) {
    const legacySize = customLegacySize(provider, snapshot.cardSizes);
    const dims = frameDimensionsForLegacySize(legacySize);
    widgets.push(
      makeProviderWidget(
        `w-usage-provider-${provider}`,
        "providerCard",
        provider,
        { x: 0, y: hiddenY, w: dims.w, h: dims.h },
        true,
        legacySize,
        snapshot,
      ),
    );
    hiddenY += dims.h;
  }

  return {
    id: "screen-usage",
    name: "Usage",
    kind: "grid",
    builtInRole: "usage",
    icon: "gauge.with.dots.needle.50percent",
    grid: { columns: LAYOUT_GRID_COLUMNS, packing: "vertical", rowUnit: "standard" },
    widgets,
    groups: [],
  };
}

function buildSystemScreen(): LayoutScreen {
  return {
    id: "screen-system",
    name: "System",
    kind: "grid",
    builtInRole: "system",
    icon: "cpu",
    grid: { columns: LAYOUT_GRID_COLUMNS, packing: "vertical", rowUnit: "standard" },
    widgets: [
      {
        id: "w-system-cpu",
        kind: "resourceMetric",
        title: "CPU",
        source: { domain: "system", targetId: "cpu" },
        frame: { x: 0, y: 0, w: 4, h: 2 },
        hidden: false,
        locked: false,
      },
      {
        id: "w-system-memory",
        kind: "resourceMetric",
        title: "Memory",
        source: { domain: "system", targetId: "memory" },
        frame: { x: 4, y: 0, w: 4, h: 2 },
        hidden: false,
        locked: false,
      },
      {
        id: "w-system-disk",
        kind: "resourceMetric",
        title: "Disk",
        source: { domain: "system", targetId: "disk" },
        frame: { x: 8, y: 0, w: 4, h: 2 },
        hidden: false,
        locked: false,
      },
    ],
    groups: [],
  };
}

function buildShelfScreen(snapshot: LegacyLayoutSnapshot): LayoutScreen {
  return {
    id: "screen-shelf",
    name: "Shelf",
    kind: "shelf",
    builtInRole: "shelf",
    icon: "photo.stack",
    grid: { columns: LAYOUT_GRID_COLUMNS, packing: "none", rowUnit: "standard" },
    widgets: [],
    groups: [],
    shelf: normalizeShelf({
      expanded: snapshot.shelfExpanded,
      compactColumns: 2,
      expandedColumns: 4,
      retentionDays: Math.max(0, snapshot.shelfRetentionDays),
      captureEnabled: true,
      showFooterActions: true,
    }),
  };
}

function makeProviderWidget(
  id: string,
  kind: LayoutWidgetKind,
  provider: string,
  frame: LayoutFrame,
  hidden: boolean,
  legacySize: string | undefined,
  snapshot: LegacyLayoutSnapshot,
): LayoutWidget {
  const windowId = snapshot.cardWindows[provider] ?? defaultWindowForProvider(provider);
  const surfaceToken = snapshot.cardColors[provider] ?? defaultBrandTokenForProvider(provider);

  const options: Record<string, LayoutOptionValue> = {};
  if (legacySize !== undefined) options.legacySize = legacySize;
  if (snapshot.panelOrder === "closestToLimit") options.orderMode = "closestToLimit";
  const hiddenWins = snapshot.hiddenCardWindows[provider];
  if (hiddenWins && hiddenWins.length > 0) options.hiddenWindows = [...hiddenWins].sort();

  const widget: LayoutWidget = {
    id,
    kind,
    title: providerDisplayName(provider),
    source: { domain: "provider", targetId: provider, scope: windowId },
    frame,
    hidden,
    locked: false,
    themeRef: { surfaceToken },
  };
  if (Object.keys(options).length > 0) widget.options = options;
  return widget;
}

function repairProviderOrder(saved: readonly string[]): string[] {
  const result: string[] = [];
  const seen = new Set<string>();
  const known = new Set<string>(KNOWN_PROVIDERS);
  for (const entry of saved) {
    if (known.has(entry) && !seen.has(entry)) {
      seen.add(entry);
      result.push(entry);
    }
  }
  for (const provider of KNOWN_PROVIDERS) {
    if (!seen.has(provider)) {
      seen.add(provider);
      result.push(provider);
    }
  }
  return result;
}

function resolveLegacySizes(
  layout: string,
  cards: readonly string[],
  savedCustomSizes: Record<string, string>,
): Map<string, string> {
  const out = new Map<string, string>();
  cards.forEach((provider, index) => {
    let size: string;
    switch (layout) {
      case "grid":
        size = "m";
        break;
      case "list":
        size = "s";
        break;
      case "auto":
        size = cards.length === 1 ? "l" : cards.length === 2 ? "m" : index === 0 ? "l" : "s";
        break;
      default:
        size = customLegacySize(provider, savedCustomSizes);
        break;
    }
    out.set(provider, size);
  });
  return out;
}

function customLegacySize(provider: string, saved: Record<string, string>): string {
  const candidate = saved[provider];
  if (candidate === "s" || candidate === "m" || candidate === "l") return candidate;
  return provider === "claude" ? "l" : "m";
}

function frameDimensionsForLegacySize(size: string): { w: number; h: number } {
  switch (size) {
    case "l":
      return { w: 12, h: 3 };
    case "s":
      return { w: 12, h: 1 };
    default:
      return { w: 6, h: 2 };
  }
}

function defaultWindowForProvider(provider: string): string {
  if (provider === "claude" || provider === "antigravity") return "5h";
  if (provider === "cursor") return "total";
  return "highest";
}

function defaultBrandTokenForProvider(provider: string): string {
  switch (provider) {
    case "claude":
      return "coral";
    case "codex":
      return "mono";
    case "cursor":
      return "lavender";
    case "antigravity":
      return "sky";
    default:
      return "neutral";
  }
}

function providerDisplayName(provider: string): string {
  switch (provider) {
    case "claude":
      return "Claude";
    case "codex":
      return "Codex";
    case "cursor":
      return "Cursor";
    case "antigravity":
      return "Antigravity";
    default:
      return provider.length > 0 ? provider[0].toUpperCase() + provider.slice(1) : provider;
  }
}

function screenIdForLegacyTab(tab: string, available: readonly LayoutScreen[]): string {
  let preferred: string;
  switch (tab) {
    case "dashboard":
      preferred = "screen-dashboard";
      break;
    case "usage":
      preferred = "screen-usage";
      break;
    case "system":
      preferred = "screen-system";
      break;
    case "shelf":
      preferred = "screen-shelf";
      break;
    default:
      preferred = available[0]?.id ?? "screen-usage";
      break;
  }
  if (available.some((s) => s.id === preferred)) return preferred;
  return available[0]?.id ?? "screen-usage";
}
