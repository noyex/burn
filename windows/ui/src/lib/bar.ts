// Pure changes to the custom taskbar widget (`MenuBarSettingsView.swift`). Each returns a new
// object; what the widget then shows comes back from the app in `Snapshot.widget` and `barPreview`.

import { remaining } from "./format";
import { HIGHEST, defaultWindow } from "./layout";
import { level } from "./level";
import { showsInWidget, widgetWindow } from "./settings";
import {
  PROVIDERS,
  PROVIDER_NAME,
  limitsOf,
  type AccountID,
  type AccountSnapshot,
  type BarConfig,
  type BarItem,
  type BarLook,
  type BarTone,
  type LimitWindow,
  type ProviderId,
  type Snapshot,
} from "./types";

export const DEFAULT_LOOK: BarLook = { icon: true, name: false, percent: true, gauge: "none", tone: "system" };
export const DEFAULT_THRESHOLD = 20;
export const TONES: BarTone[] = ["system", "accent", "coral", "mono", "lavender", "sky"];

export const defaultBar = (): BarConfig => ({
  customized: false,
  items: [],
  look: { ...DEFAULT_LOOK },
  lowOnly: false,
  lowThreshold: DEFAULT_THRESHOLD,
  sortsByUsage: false,
});

export const barOf = (snap: Snapshot): BarConfig => snap.settings.bar ?? defaultBar();

const newId = () => (globalThis.crypto?.randomUUID?.() ?? `${Date.now()}-${Math.random()}`).toUpperCase();

const hex = (value: string) => Array.from(new TextEncoder().encode(value), (b) => b.toString(16).padStart(2, "0")).join("");
/** The id of a provider's own signed-in account (`Account::local_id`). */
export const localId = (p: ProviderId): AccountID => `${p}/${hex(`local.${p}`)}/${hex("default")}`;

export const clampThreshold = (v: number) => Math.min(Math.max(Math.round(v), 1), 99);
/** Steps of five, so a threshold typed into the file as 23 still steps cleanly. */
export const stepUp = (v: number) => clampThreshold((Math.floor(v / 5) + 1) * 5);
export const stepDown = (v: number) => clampThreshold(Math.floor((v - 1) / 5) * 5);

export const lookOf = (bar: BarConfig, item: BarItem): BarLook => item.look ?? bar.look;
export const isLowOnly = (bar: BarConfig, item: BarItem) => item.lowOnly ?? bar.lowOnly;
export const thresholdOf = (bar: BarConfig, item: BarItem) => clampThreshold(item.lowThreshold ?? bar.lowThreshold);

/** Turns the custom widget on. The first time it starts from what the widget shows now, so nothing moves. */
export function setCustomized(snap: Snapshot, on: boolean): BarConfig {
  const bar = barOf(snap);
  if (!on || bar.items.length > 0) return { ...bar, customized: on };
  const s = snap.settings;
  const items: BarItem[] = [];
  for (const p of PROVIDERS.filter((p) => snap.connected.includes(p) && showsInWidget(s, p))) {
    const windows = limitsOf(snap.limits[p])?.windows ?? [];
    let ids = widgetWindow(s, p).split(",").map((w) => w.trim()).filter(Boolean);
    if (ids.includes("all")) ids = windows.filter((w) => !w.minor).map((w) => w.id);
    if (ids.length > 1) ids = ids.filter((id) => windows.some((w) => w.id === id));
    if (ids.length === 0) ids = [HIGHEST];
    // A provider's further windows sat right after the first one, without a logo.
    ids.forEach((window, i) =>
      items.push({ id: newId(), account: localId(p), provider: p, window, startsGroup: false, ...(i > 0 ? { look: { ...bar.look, icon: false } } : {}) }),
    );
  }
  return { ...bar, customized: true, items };
}

export const resetBar = (): BarConfig => defaultBar();

export function updateItem(bar: BarConfig, id: string, change: Partial<BarItem>): BarConfig {
  return { ...bar, items: bar.items.map((i) => (i.id === id ? { ...i, ...change } : i)) };
}

export function addItem(bar: BarConfig, item: Omit<BarItem, "id" | "startsGroup"> & Partial<Pick<BarItem, "id">>): [BarConfig, string] {
  const full: BarItem = { startsGroup: false, ...item, id: item.id ?? newId() };
  return [{ ...bar, items: [...bar.items, full] }, full.id];
}

/** Removes an entry; a group it started carries on from the next entry. */
export function removeItem(bar: BarConfig, id: string): BarConfig {
  const at = bar.items.findIndex((i) => i.id === id);
  if (at < 0) return bar;
  const removed = bar.items[at];
  const items = bar.items.filter((i) => i.id !== id);
  if (removed.startsGroup && at < items.length) items[at] = { ...items[at], startsGroup: true };
  return { ...bar, items };
}

export function moveItem(bar: BarConfig, id: string, by: number): BarConfig {
  const from = bar.items.findIndex((i) => i.id === id);
  const to = from + by;
  if (from < 0 || to < 0 || to >= bar.items.length) return bar;
  const items = [...bar.items];
  const [item] = items.splice(from, 1);
  items.splice(to, 0, item);
  return { ...bar, items };
}

// ---- Who an entry follows -------------------------------------------------------------------

/** `account:<id>`, `any`, `provider:<p>` or `group:<id>`: one value a dropdown can hold. */
export function targetOf(item: BarItem): string {
  if (item.account) return `account:${item.account}`;
  if (item.group) return `group:${item.group}`;
  if (item.provider) return `provider:${item.provider}`;
  return "any";
}

export function applyTarget(item: BarItem, target: string, snap: Snapshot): BarItem {
  const next: BarItem = { ...item, account: null, provider: null, group: null };
  const [kind, ...rest] = target.split(":");
  const value = rest.join(":");
  if (kind === "account") {
    next.account = value;
    next.provider = snap.accounts[value]?.account.provider ?? null;
  } else if (kind === "provider") next.provider = value as ProviderId;
  else if (kind === "group") next.group = value;
  return next;
}

const sortedAccounts = (snap: Snapshot): AccountSnapshot[] =>
  Object.values(snap.accounts)
    .filter((s): s is AccountSnapshot => s != null)
    .sort((a, b) => PROVIDERS.indexOf(a.account.provider) - PROVIDERS.indexOf(b.account.provider) || a.account.id.localeCompare(b.account.id));

export function targetTitle(target: string, snap: Snapshot): string {
  const [kind, ...rest] = target.split(":");
  const value = rest.join(":");
  const prefs = snap.settings.accountSettings.preferences;
  switch (kind) {
    case "account": {
      const account = snap.accounts[value]?.account;
      if (!account) return "Signed-out account";
      const label = prefs[value]?.label || account.label;
      const name = PROVIDER_NAME[account.provider];
      if (label) return `${name} · ${label}`;
      const same = sortedAccounts(snap).filter((s) => s.account.provider === account.provider).length;
      return same > 1 ? `${name} account` : name;
    }
    case "provider":
      return `Most used ${PROVIDER_NAME[value as ProviderId] ?? value}`;
    case "group": {
      const group = snap.settings.accountSettings.groups.find((g) => g.id === value);
      return group ? `Most used in ${group.name}` : "Removed group";
    }
    default:
      return "Most used";
  }
}

/** Every choice for "Shows", keeping the current one listed even after its account or group is gone. */
export function targets(snap: Snapshot, current?: string): { id: string; label: string }[] {
  const accounts = sortedAccounts(snap);
  const ids = [
    ...accounts.map((s) => `account:${s.account.id}`),
    "any",
    ...PROVIDERS.filter((p) => accounts.some((s) => s.account.provider === p)).map((p) => `provider:${p}`),
    ...snap.settings.accountSettings.groups.map((g) => `group:${g.id}`),
  ];
  if (current && !ids.includes(current)) ids.unshift(current);
  return ids.map((id) => ({ id, label: targetTitle(id, snap) }));
}

/** The accounts an entry may show (`bar::candidates`). */
export function candidates(item: BarItem, snap: Snapshot): AccountSnapshot[] {
  const all = sortedAccounts(snap);
  if (item.account) return all.filter((s) => s.account.id === item.account);
  const { groups, preferences } = snap.settings.accountSettings;
  const group = item.group ? groups.find((g) => g.id === item.group) : null;
  if (item.group && !group) return [];
  return all.filter(
    (s) =>
      (!item.provider || s.account.provider === item.provider) &&
      (!group || group.accountIDs.includes(s.account.id)) &&
      preferences[s.account.id]?.showsInBar !== false,
  );
}

/** Every window the entry's accounts report, so a limit can be picked before it shows on all of them. */
export function windowsOf(item: BarItem, snap: Snapshot): LimitWindow[] {
  const seen = new Set<string>();
  return candidates(item, snap)
    .flatMap((s) => limitsOf(s.state)?.windows ?? [])
    .filter((w) => !seen.has(w.id) && seen.add(w.id) != null);
}

/** The window a new entry for an account starts on: its own taskbar choice, else the provider's. */
export function defaultWindowFor(snap: Snapshot, id: AccountID): string {
  const own = snap.settings.accountSettings.preferences[id]?.barWindow;
  if (own) return own;
  const p = snap.accounts[id]?.account.provider;
  if (!p || id !== localId(p)) return HIGHEST;
  const choice = widgetWindow(snap.settings, p);
  return choice.includes(",") || choice === "all" ? defaultWindow(p) : choice;
}

/** What the entry shows now, or why it doesn't. */
export function status(item: BarItem, snap: Snapshot): string {
  const bar = barOf(snap);
  const preview = snap.barPreview?.[item.id];
  if (!preview) {
    if (item.group && !snap.settings.accountSettings.groups.some((g) => g.id === item.group)) return "Group was removed";
    if (item.account && !snap.accounts[item.account]) return "Not signed in";
    return "No data yet";
  }
  const parts = [`${preview.windowLabel} · ${remaining(preview.percent)}% left`];
  if (!item.account) parts.push([PROVIDER_NAME[preview.provider], preview.name].filter(Boolean).join(" "));
  if (preview.stale) parts.push("not updated");
  if (isLowOnly(bar, item) && remaining(preview.percent) > thresholdOf(bar, item)) parts.push(`hidden until ${thresholdOf(bar, item)}%`);
  return parts.join(" · ");
}

/** The color an entry is drawn in: the alert colors win, then the tone, then the text color. */
export function entryColor(used: number, tone: BarTone): string {
  const l = level(used);
  if (l === "warn") return "light-dark(var(--warn-on-light), var(--warn-on-dark))";
  if (l === "full") return "light-dark(var(--full-on-light), var(--full-on-dark))";
  return tone === "system" ? "var(--text)" : `var(--${tone})`;
}

export const toneTitle = (t: BarTone) => (t === "system" ? "Taskbar text" : t[0].toUpperCase() + t.slice(1));
