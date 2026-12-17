// Demo data for working on the UI outside the app (same values as docs/screenshot.png).

import { HIGHEST, defaultWindow, pickWindow } from "./layout";
import type {
  AccountSnapshot,
  BarConfig,
  BarPreview,
  Period,
  ProviderId,
  Settings,
  ShelfItem,
  Snapshot,
  ThemeState,
  UsageBucket,
  UsageSummary,
  WidgetEntry,
} from "./types";
import { limitsOf } from "./types";
import fixture from "./demo-themes.json";

const h = 3_600_000;
const d = 24 * h;

const settings: Settings = {
  widgetHidden: [],
  widgetWindows: {},
  panelHidden: [],
  cardSizes: {},
  cardColors: {},
  cardWindows: {},
  hiddenCardWindows: {},
  providerOrder: ["claude", "codex", "cursor", "antigravity"],
  panelLayout: "custom",
  panelOrder: "manual",
  showsSpending: true,
  tab: "usage",
  shelfExpanded: false,
  shelfRetentionDays: 7,
  trayOnly: false,
  accountSettings: { preferences: {}, groups: [] },
  bar: {
    customized: false,
    items: [],
    look: { icon: true, name: false, percent: true, gauge: "none", tone: "system" },
    lowOnly: false,
    lowThreshold: 20,
    sortsByUsage: false,
  },
};

/** The themes that ship with Burn as the app would report them (kept current by `burn-core/tests/demo_themes.rs`). */
const themes = fixture as unknown as { state: ThemeState; looks: Record<string, ThemeState["look"]> };

/** The demo state with `id` turned on; null or an unknown name is the built-in look. */
export function demoTheme(id: string | null): ThemeState {
  const entry = themes.state.available.find((t) => t.id === id);
  if (!entry) return themes.state;
  return { ...themes.state, selected: entry.id, title: entry.title, look: themes.looks[entry.id] };
}

const SHAPES: [number, number][] = [[1920, 1080], [1280, 720], [2560, 1440], [800, 600], [1920, 1080], [1600, 900], [1366, 768], [1920, 1200], [1024, 768]];
const shelf: ShelfItem[] = SHAPES.map(([width, height], i) => ({
  path: `C:\\Users\\you\\Pictures\\Burn\\Screenshot ${i + 1}.png`,
  thumb: `C:\\Users\\you\\Pictures\\Burn\\.thumbs\\${i + 1}.png`,
  date: Date.now() - i * 37 * 60_000,
  width,
  height,
}));

function usage(period: Period): UsageSummary {
  const now = new Date();
  const today = new Date(now.getFullYear(), now.getMonth(), now.getDate()).getTime();
  const daily = [210, 48, 96, 41, 52, 312, 196];
  let buckets: UsageBucket[];
  let unit: UsageSummary["unit"] = "day";
  if (period === "today") {
    unit = "hour";
    buckets = Array.from({ length: 24 }, (_, i) => ({
      start: today + i * h,
      cost: i <= now.getHours() && i > 8 ? { claude: 2 + ((i * 7) % 5) * 1.6, codex: i % 4 === 0 ? 0.4 : 0 } : {},
    }));
  } else if (period === "all") {
    unit = "week";
    buckets = Array.from({ length: 8 }, (_, i) => ({ start: today - (7 - i) * 7 * d, cost: { claude: 180 + i * 90, codex: i * 2 } }));
  } else {
    const n = period === "week" ? 7 : 30;
    buckets = Array.from({ length: n }, (_, i) => ({ start: today - (n - 1 - i) * d, cost: { claude: daily[i % 7] * 0.5, codex: i % 5 === 0 ? 0.04 : 0 } }));
  }
  const byProvider: Partial<Record<ProviderId, number>> = {};
  for (const b of buckets) for (const [p, c] of Object.entries(b.cost)) byProvider[p as ProviderId] = (byProvider[p as ProviderId] ?? 0) + (c ?? 0);
  const cost = Object.values(byProvider).reduce((a, b) => a + (b ?? 0), 0);
  return { period, cost, tokens: Math.round(cost * 2_200_000), byProvider, buckets, unit };
}

const hex = (value: string) => Array.from(new TextEncoder().encode(value), (byte) => byte.toString(16).padStart(2, "0")).join("");
const accountId = (provider: ProviderId, source: string, key: string) => `${provider}/${hex(source)}/${hex(key)}`;

export function demoSnapshot(kind: string | null, period: Period = "week", theme: string | null = null): Snapshot {
  const snap = providerSnapshot(kind, period, theme);
  const accounts: Record<string, AccountSnapshot> = {};
  for (const provider of snap.connected) {
    const state = snap.limits[provider];
    if (!state) continue;
    const sourceID = `local.${provider}`;
    const id = accountId(provider, sourceID, "default");
    accounts[id] = { account: { id, sourceID, provider, label: null }, state };
  }
  const widget: WidgetEntry[] = snap.connected.flatMap((p) => {
    const limits = limitsOf(snap.limits[p]);
    const w = limits && pickWindow(defaultWindow(p), limits);
    if (!w) return [];
    return [{ provider: p, used: w.percent, resetsAt: w.resetsAt, logo: true, sub: false, name: null, percent: true, gauge: "none", tone: "system", stale: false, divider: false }];
  });
  const result: Snapshot = { ...snap, accounts, widget, barPreview: {} };
  return kind === "bar" ? customBar(result) : result;
}

/** `?demo=bar`: two Codex accounts with different windows (one read two hours ago), one offline, an
    account group, and a custom widget, as the app would report them. */
function customBar(snap: Snapshot): Snapshot {
  const now = Date.now();
  const codex = (key: string, label: string, state: AccountSnapshot["state"]): AccountSnapshot => {
    const id = accountId("codex", "proxy", key);
    return { account: { id, sourceID: "proxy", provider: "codex", label }, state };
  };
  const window = (id: string, percent: number) => ({ id, label: id === "5h" ? "5h" : "Week", percent, resetsAt: now + 3 * h, minor: false });
  const team = codex("team", "Team", { state: "loaded", limits: { provider: "codex", plan: "Plus", fetchedAt: now, windows: [window("5h", 22), window("week", 47)] } });
  const side = codex("side", "Side", { state: "loaded", limits: { provider: "codex", plan: "Pro", fetchedAt: now - 2 * h, windows: [window("week", 86)] } });
  const old = codex("old", "Old", { state: "failed", message: "Offline", last: null });
  const claude = accountId("claude", "local.claude", "default");
  const accounts = { ...snap.accounts, [team.account.id]: team, [side.account.id]: side, [old.account.id]: old };
  const look = { icon: true, name: false, percent: true, gauge: "none", tone: "system" } as const;
  const bar: BarConfig = {
    customized: true,
    look,
    lowOnly: false,
    lowThreshold: 20,
    sortsByUsage: false,
    items: [
      { id: "claude", account: claude, provider: "claude", window: "5h", startsGroup: false, look: { ...look, gauge: "ring", tone: "coral" } },
      { id: "team", account: team.account.id, provider: "codex", window: "5h", startsGroup: true, look: { ...look, name: true, gauge: "bar" } },
      { id: "side", account: side.account.id, provider: "codex", window: "5h", startsGroup: false, look: { ...look, name: true }, nickname: "Side" },
      { id: "old", account: old.account.id, provider: "codex", window: HIGHEST, startsGroup: false },
      { id: "work", group: "work", window: HIGHEST, startsGroup: true, look: { ...look, gauge: "ring" } },
      { id: "cursor", account: accountId("cursor", "local.cursor", "default"), provider: "cursor", window: HIGHEST, startsGroup: true, lowOnly: true },
    ],
  };
  const entry = (provider: ProviderId, used: number, more: Partial<WidgetEntry> = {}): WidgetEntry => ({
    provider, used, resetsAt: now + 3 * h, logo: true, sub: false, name: null, percent: true, gauge: "none", tone: "system", stale: false, divider: false, ...more,
  });
  const widget = [
    entry("claude", 49, { gauge: "ring", tone: "coral" }),
    entry("codex", 22, { name: "Team", gauge: "bar", divider: true }),
    entry("codex", 86, { name: "Side", stale: true }),
    entry("claude", 81, { gauge: "ring", divider: true }),
  ];
  const preview = (accountId: string, provider: ProviderId, name: string | null, windowLabel: string, percent: number, stale = false): BarPreview => ({
    accountId, provider, name, windowLabel, percent, stale,
  });
  const barPreview = {
    claude: preview(claude, "claude", null, "5h", 49),
    team: preview(team.account.id, "codex", "Team", "5h", 22),
    side: preview(side.account.id, "codex", "Side", "Week", 86, true),
    work: preview(claude, "claude", null, "Week", 81),
    cursor: preview(accountId("cursor", "local.cursor", "default"), "cursor", null, "Month", 0),
  };
  const settings: Settings = {
    ...snap.settings,
    bar,
    accountSettings: {
      preferences: { [side.account.id]: { label: "Side gig" } },
      groups: [{ id: "work", name: "Work", accountIDs: [claude, team.account.id] }],
    },
  };
  return { ...snap, accounts, settings, widget, barPreview };
}

/** What the app reports apart from what it derives: the accounts and what the widget shows. */
type Base = Omit<Snapshot, "accounts" | "widget" | "barPreview">;

function providerSnapshot(kind: string | null, period: Period, theme: string | null): Base {
  const now = Date.now();
  const base: Base = {
    connected: ["claude", "codex", "cursor"],
    limits: {
      claude: {
        state: "loaded",
        limits: {
          provider: "claude",
          plan: "Max 5x",
          fetchedAt: now,
          windows: [
            { id: "5h", label: "5h", percent: 49, resetsAt: now + 4 * h + 15 * 60_000, minor: false },
            { id: "week", label: "Week", percent: 81, resetsAt: now + 5 * h + 15 * 60_000, minor: false },
            { id: "week_fable", label: "Fable", percent: 34, resetsAt: now + 3 * d, minor: true },
          ],
        },
      },
      codex: {
        state: "loaded",
        limits: { provider: "codex", plan: "Free", fetchedAt: now, windows: [{ id: "month", label: "Month", percent: 12, resetsAt: now + 3 * d + 2 * h, minor: false }] },
      },
      cursor: {
        state: "loaded",
        limits: {
          provider: "cursor",
          plan: "Pro",
          fetchedAt: now,
          windows: [
            { id: "total", label: "Month", percent: 0, resetsAt: now + 11 * d, minor: false },
            { id: "api", label: "API", percent: 0, resetsAt: now + 11 * d, minor: false },
          ],
        },
      },
    },
    usage: usage(period),
    usageError: null,
    period,
    lastSync: now - 20_000,
    syncing: false,
    importPercent: null,
    hasUsage: true,
    shelf,
    settings,
    theme: demoTheme(theme),
    launchAtLogin: true,
    update: null,
    updating: false,
    version: "0.1.0",
  };
  switch (kind) {
    case "loading":
      return { ...base, limits: { claude: { state: "loading" }, codex: { state: "loading" }, cursor: { state: "loading" } }, usage: null };
    case "signedOut":
      return { ...base, limits: { ...base.limits, codex: { state: "signedOut" }, cursor: { state: "failed", message: "No connection", last: null } } };
    case "empty":
      return { ...base, connected: [], limits: {}, usage: null, hasUsage: false };
    case "emptyShelf":
      return { ...base, shelf: [] };
    case "importing":
      return { ...base, usage: null, hasUsage: false, syncing: true, importPercent: 42 };
    default:
      return base;
  }
}

export { usage as demoUsage };
