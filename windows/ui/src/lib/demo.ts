// Demo data for working on the UI outside the app (same values as docs/screenshot.png).

import type {
  AccountSnapshot,
  LimitState,
  Period,
  ProviderId,
  ProxyView,
  SavedImage,
  SavedTheme,
  Settings,
  ShelfItem,
  Snapshot,
  ThemeLook,
  ThemePreviewState,
  ThemeState,
  ThemeStudioMeta,
  UsageBucket,
  UsageSummary,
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

export function demoSnapshot(kind: string | null, period: Period = "week", theme: string | null = null): Snapshot {
  const snap = providerSnapshot(kind, period, theme);
  const hex = (value: string) => Array.from(new TextEncoder().encode(value), (byte) => byte.toString(16).padStart(2, "0")).join("");
  const accounts: Record<string, AccountSnapshot> = {};
  function add(provider: ProviderId, sourceID: string, key: string, state: LimitState, label: string | null = null, lastUsedAt?: number) {
    const id = `${provider}/${hex(sourceID)}/${hex(key)}`;
    accounts[id] = { account: { id, sourceID, provider, label, lastUsedAt }, state };
    return id;
  }
  for (const provider of snap.connected) {
    const state = snap.limits[provider];
    if (!state) continue;
    add(provider, `local.${provider}`, "default", state);
  }
  const proxyParam = typeof location !== "undefined" ? new URLSearchParams(location.search).get("proxy") : null;
  const proxyView = proxyParam ? demoProxyView(demoProxyStatus(proxyParam)) : undefined;

  if (proxyParam === "codex-group" || proxyParam === "offline") {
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
    const workId = `codex/${hex("cliproxy")}/${hex("demo-codex-1")}`;
    const sideId = `codex/${hex("cliproxy")}/${hex("demo-codex-2")}`;
    if (proxyParam === "codex-group") {
      add("codex", "cliproxy", "demo-codex-1", codex("Pro", 24), "Work Codex");
      add("codex", "cliproxy", "demo-codex-2", codex("Plus", 100), "Side Codex");
    }
    return {
      ...snap,
      accounts,
      proxy: proxyView,
      settings: {
        ...snap.settings,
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
  }
  if (kind !== "accounts") return { ...snap, accounts, ...(proxyView ? { proxy: proxyView } : {}) };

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
  const claude = Object.values(accounts).find((s) => s.account.provider === "claude")!.account.id;
  return {
    ...snap,
    accounts,
    settings: { ...snap.settings, showsSpending: false, accountSettings: {
      preferences: { [claude]: { label: "Studio" } },
      groups: [{ id: "team", name: "Team accounts", accountIDs: [work, claude, lab], layout: "combined", color: "sky", icon: "briefcase" }],
    } },
  };
}

function providerSnapshot(kind: string | null, period: Period, theme: string | null): Omit<Snapshot, "accounts"> {
  const now = Date.now();
  const base: Omit<Snapshot, "accounts"> = {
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
