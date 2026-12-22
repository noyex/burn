// Demo data for working on the UI outside the app (same values as docs/screenshot.png).

import { HIGHEST, defaultWindow, pickWindow } from "./layout";
import { barOf, candidates, isLowOnly, lookOf, thresholdOf } from "./bar";
import { remaining } from "./format";
import {
  limitsOf,
  type AccountSnapshot,
  type BarConfig,
  type BarPreview,
  type LimitState,
  type Period,
  type ProviderId,
  type ProxyView,
  type SavedImage,
  type SavedTheme,
  type Settings,
  type ShelfItem,
  type Snapshot,
  type ThemeLook,
  type ThemePreviewState,
  type ThemeState,
  type ThemeStudioMeta,
  type UsageBucket,
  type UsageSummary,
  type WidgetEntry,
} from "./types";
import fixture from "./demo-themes.json";
import loudFixture from "./layoutEditor/preview-loud-theme.json";
import {
  cloneDoc,
  compileDraftToLook,
  computeLookSwatch,
  lookToDraftDocument,
  slugifyId,
  type ImagePreviewEntry,
  type ThemeDocument,
} from "./themeStudio";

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
  appearance: "system",
  favoriteThemes: [],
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
const loudLook = (loudFixture as unknown as { loud: ThemeLook }).loud;

/** In-memory demo store for custom themes and preview images when running outside Tauri. */
const demoCustomDocs = new Map<string, ThemeDocument>();
const demoCustomLooks = new Map<string, ThemeLook>();
const demoImages = new Map<string, ImagePreviewEntry>();
let demoSelectedId: string | null = null;

function allDemoAvailable(): ThemeState["available"] {
  const customEntries = [...demoCustomDocs.entries()].map(([id, doc]) => {
    const look = demoCustomLooks.get(id) ?? compileDraftToLook(doc, Object.fromEntries(demoImages));
    return {
      id,
      title: (doc.name && doc.name.trim()) || id,
      builtIn: false,
      swatch: computeLookSwatch(compileDraftToLook(doc, Object.fromEntries(demoImages))),
      look,
    };
  });
  const customIds = new Set(customEntries.map((e) => e.id.toLowerCase()));
  const builtIns = themes.state.available.filter((t) => !customIds.has(t.id.toLowerCase()));
  return [
    ...builtIns,
    ...customEntries.map(({ id, title, builtIn, swatch }) => ({ id, title, builtIn, swatch })),
  ];
}

/** Look of any built-in or demo-saved theme (for hover preview & editing in browser demo). */
export function demoLookOf(id: string | null): ThemeLook {
  if (!id) return themes.state.look;
  if (id === "loud") return loudLook;
  return demoCustomLooks.get(id) ?? themes.looks[id] ?? themes.state.look;
}

/** The demo state with `id` turned on; null or an unknown name is the built-in look. */
export function demoTheme(id: string | null): ThemeState {
  const available = allDemoAvailable();
  if (id === "loud") {
    demoSelectedId = "loud";
    return { ...themes.state, selected: "loud", title: "Loud QA", available, look: loudLook };
  }
  const entry = available.find((t) => t.id === id);
  if (!entry) {
    demoSelectedId = null;
    return { ...themes.state, selected: null, title: "Default", available, look: themes.state.look };
  }
  demoSelectedId = entry.id;
  return { ...themes.state, selected: entry.id, title: entry.title, available, look: demoLookOf(entry.id) };
}

export function demoReadThemeJson(id: string | null): ThemeDocument {
  if (!id) return {};
  const saved = demoCustomDocs.get(id);
  if (saved) return cloneDoc(saved);
  const entry = themes.state.available.find((t) => t.id === id);
  if (!entry) return {};
  return lookToDraftDocument(themes.looks[id] ?? themes.state.look, entry.title);
}

export function demoPreviewThemeJson(doc: ThemeDocument): ThemePreviewState {
  const look = compileDraftToLook(doc, Object.fromEntries(demoImages));
  return { look, swatch: computeLookSwatch(look), issues: [], diagnostics: [] };
}

export function demoSaveThemeNew(desiredId: string, doc: ThemeDocument, select = true): SavedTheme {
  const base = slugifyId(desiredId || doc.name || "custom-theme");
  const existing = new Set(allDemoAvailable().map((e) => e.id.toLowerCase()));
  let attempt = 1;
  let id = base;
  while (existing.has(id.toLowerCase())) {
    attempt += 1;
    id = `${base}-${attempt}`;
  }
  const clean = cloneDoc(doc);
  const title = (clean.name && clean.name.trim()) || id;
  demoCustomDocs.set(id, clean);
  demoCustomLooks.set(id, compileDraftToLook(clean, Object.fromEntries(demoImages)));
  if (select) {
    demoSelectedId = id;
  }
  return { id, path: `${themes.state.folder}\\${id}.json`, title };
}

export function demoDeleteTheme(id: string): void {
  if (!demoCustomDocs.has(id)) return;
  demoCustomDocs.delete(id);
  demoCustomLooks.delete(id);
  if (demoSelectedId === id) {
    demoSelectedId = null;
  }
}

export function demoDuplicateTheme(sourceId: string | null, desiredName?: string): SavedTheme {
  const doc = demoReadThemeJson(sourceId);
  const baseTitle =
    (doc.name && doc.name.trim()) ||
    allDemoAvailable().find((t) => t.id === sourceId)?.title ||
    "Default";
  const nextTitle = desiredName?.trim() || `${baseTitle} Copy`;
  doc.name = nextTitle;
  const slug = sourceId ? `${sourceId}-copy` : nextTitle;
  return demoSaveThemeNew(slug, doc);
}

export function demoSaveThemeImage(fileName: string, dataUrl: string): SavedImage {
  const stem = slugifyId(fileName.replace(/\.[^.]+$/, "") || "background");
  const ext = /\.jpe?g$/i.test(fileName) ? "jpg" : "png";
  let attempt = 1;
  let file = `${stem}.${ext}`;
  while (demoImages.has(file)) {
    attempt += 1;
    file = `${stem}-${attempt}.${ext}`;
  }
  const version = Date.now();
  demoImages.set(file, { path: dataUrl, version });
  return { file, path: dataUrl, version };
}

export function demoStudioMeta(): ThemeStudioMeta {
  return {
    installedFonts: [
      "Segoe UI",
      "Segoe UI Variable Text",
      "Cascadia Mono",
      "Consolas",
      "Inter",
      "JetBrains Mono",
      "IBM Plex Sans",
      "Georgia",
    ],
    images: [...demoImages.keys()].sort(),
  };
}

export function demoCurrentThemeState(): ThemeState {
  return demoTheme(demoSelectedId);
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
    const hour = new Date(now).setMinutes(0, 0, 0);
    buckets = Array.from({ length: 25 }, (_, i) => ({
      start: hour - (24 - i) * h,
      cost: i > 8 ? { claude: 2 + ((i * 7) % 5) * 1.6, codex: i % 4 === 0 ? 0.4 : 0 } : {},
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

export function demoProxyView(status: ProxyView["status"]): ProxyView {
  const connected = status === "connected";
  return {
    endpoint: status === "notRunning" ? null : "http://127.0.0.1:8317",
    status,
    version: connected ? "8.1.28" : null,
    message: null,
    accounts: connected ? [
      { key: "demo-codex-1", label: "Work Codex", provider: "codex", status: "Active", disabled: false, requiresSignIn: false, priority: 10, weight: 2 },
      { key: "demo-codex-2", label: "Side Codex", provider: "codex", status: "Cooling down", disabled: false, requiresSignIn: false, priority: 5, weight: 1 },
      { key: "demo-claude", label: "Studio", provider: "claude", status: "Active", disabled: false, requiresSignIn: false, priority: 1, weight: null },
    ] : [],
    otherAccounts: connected ? 1 : 0,
    managed: false,
  };
}

export function demoProxyStatus(mode: string | null): ProxyView["status"] {
  if (mode === "setup" || mode === "offline") return "notRunning";
  return mode === "key" ? "needsKey" : "connected";
}

export function demoSnapshot(kind: string | null, period: Period = "week", theme: string | null = null, proxyMode: string | null = null): Snapshot {
  const snap = providerSnapshot(kind, period, theme);
  const accounts: Record<string, AccountSnapshot> = {};
  function add(provider: ProviderId, sourceID: string, key: string, state: LimitState, label: string | null = null, lastUsedAt?: number) {
    const id = accountId(provider, sourceID, key);
    accounts[id] = { account: { id, sourceID, provider, label, lastUsedAt }, state };
    return id;
  }
  for (const provider of snap.connected) {
    const state = snap.limits[provider];
    if (!state) continue;
    add(provider, `local.${provider}`, "default", state);
  }
  const result: Snapshot = {
    ...snap,
    accounts,
    widget: defaultDemoWidget(snap),
    barPreview: {},
    ...(proxyMode ? { proxy: demoProxyView(demoProxyStatus(proxyMode)) } : {}),
  };

  if (proxyMode === "codex-group" || proxyMode === "offline") {
    const now = Date.now();
    const codex = (plan: string, percent: number): LimitState => ({
      state: "loaded",
      limits: {
        provider: "codex",
        plan,
        fetchedAt: now,
        windows: [
          { id: "5h", label: "5h", percent, resetsAt: now + 2 * h, minor: false },
          { id: "week", label: "Week", percent: 35, resetsAt: now + 4 * d, minor: false },
        ],
      },
    });
    const workId = accountId("codex", "cliproxy", "demo-codex-1");
    const sideId = accountId("codex", "cliproxy", "demo-codex-2");
    if (proxyMode === "codex-group") {
      add("codex", "cliproxy", "demo-codex-1", codex("Pro", 24), "Work Codex");
      add("codex", "cliproxy", "demo-codex-2", codex("Plus", 100), "Side Codex");
    }
    const withProxyGroup: Snapshot = {
      ...result,
      settings: {
        ...result.settings,
        accountSettings: {
          preferences: {
            [workId]: { label: "Work Codex", color: "sky", icon: "briefcase" },
            [sideId]: { label: "Side Codex", color: "coral", icon: "person" },
          },
          groups: [
            {
              id: "codex-team",
              name: "Codex team",
              accountIDs: [workId, sideId],
              layout: "combined",
              color: "lavender",
              icon: "briefcase",
            },
          ],
        },
      },
    };
    return kind === "bar" ? customBar(withProxyGroup) : withProxyGroup;
  }
  if (kind === "bar") return customBar(result);
  if (kind !== "accounts") return result;

  const now = Date.now();
  const codex = (percent: number): LimitState => ({ state: "loaded", limits: {
    provider: "codex", plan: "Plus", fetchedAt: now,
    windows: [
      { id: "5h", label: "5h", percent, resetsAt: now + 2 * h, minor: false },
      { id: "week", label: "Week", percent: 35, resetsAt: now + 4 * d, minor: false },
    ],
  } });
  const work = add("codex", "demo", "work", codex(32), "Workspace", now - 20 * 60_000);
  const lab = add("codex", "demo", "lab", codex(100), "Sandbox");
  const claude = accountId("claude", "local.claude", "default");
  return {
    ...result,
    accounts,
    settings: { ...result.settings, showsSpending: false, accountSettings: {
      preferences: { [claude]: { label: "Studio" } },
      groups: [{ id: "team", name: "Team accounts", accountIDs: [work, claude, lab], layout: "combined", color: "sky", icon: "briefcase" }],
    } },
  };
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
  const settings: Settings = {
    ...snap.settings,
    bar,
    accountSettings: {
      preferences: { ...snap.settings.accountSettings.preferences, [side.account.id]: { label: "Side gig" } },
      groups: [{ id: "work", name: "Work", accountIDs: [claude, team.account.id] }, ...snap.settings.accountSettings.groups],
    },
  };
  return refreshDemoBar({ ...snap, accounts, settings }, now);
}

function defaultDemoWidget(snap: Pick<Snapshot, "connected" | "limits">): WidgetEntry[] {
  return snap.connected.flatMap((provider) => {
    const limits = limitsOf(snap.limits[provider]);
    const window = limits && pickWindow(defaultWindow(provider), limits);
    if (!window) return [];
    return [{ provider, used: window.percent, resetsAt: window.resetsAt, logo: true, sub: false, name: null,
      percent: true, gauge: "none", tone: "system", stale: false, divider: false }];
  });
}

/** Redraws the browser preview from its synthetic accounts after a settings edit. */
export function refreshDemoBar(snap: Snapshot, now = Date.now()): Snapshot {
  const bar = barOf(snap);
  const barPreview: Snapshot["barPreview"] = {};
  const segments: WidgetEntry[][] = [[]];
  let segment = segments[0];
  let pendingBreak = false;
  for (const item of bar.items) {
    pendingBreak ||= item.startsGroup;
    let best: (BarPreview & { resetsAt: number | null }) | undefined;
    for (const { account, state } of candidates(item, snap)) {
      const limits = limitsOf(state);
      const window = limits && pickWindow(item.window, limits);
      if (!limits || !window) continue;
      const stale = state.state === "failed" || now - limits.fetchedAt > 15 * 60_000;
      if (best && (stale === best.stale ? window.percent <= best.percent : stale)) continue;
      const label = snap.settings.accountSettings.preferences[account.id]?.label;
      const name = [item.nickname, label, account.label].find((value) => value?.trim())?.trim() ?? null;
      best = { accountId: account.id, provider: account.provider, name, windowLabel: window.label,
        percent: window.percent, resetsAt: window.resetsAt, stale };
    }
    if (!best) continue;
    barPreview[item.id] = best;
    if (isLowOnly(bar, item) && remaining(best.percent) > thresholdOf(bar, item)) continue;
    if (pendingBreak && segment.length > 0) {
      segment = [];
      segments.push(segment);
    }
    pendingBreak = false;
    const look = lookOf(bar, item);
    segment.push({ provider: best.provider, used: best.percent, resetsAt: best.resetsAt, sub: false,
      logo: look.icon, name: look.name ? best.name : null, percent: look.percent || (!look.icon && look.gauge === "none"),
      gauge: look.gauge, tone: look.tone, stale: best.stale, divider: false });
  }
  const widget = bar.customized ? segments.flatMap((entries, i) => {
    if (bar.sortsByUsage) entries.sort((a, b) => b.used - a.used);
    if (i > 0) entries[0].divider = true;
    return entries;
  }) : defaultDemoWidget(snap);
  return { ...snap, barPreview, widget };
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
    shelf: shelf.map((item) => ({ ...item })),
    settings: structuredClone(settings),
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
