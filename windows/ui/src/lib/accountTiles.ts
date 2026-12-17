import { remaining } from "./format";
import { cardSecondaries, pickWindow, orderedProviders } from "./layout";
import { BRAND } from "./level";
import { cardWindowId, hiddenCardWindows } from "./settings";
import {
  limitsOf, PROVIDERS, PROVIDER_NAME, type AccountGroup, type AccountID, type AccountIcon,
  type AccountSnapshot, type CardColor, type LimitWindow, type ProviderId, type Settings, type Snapshot,
} from "./types";

export interface AccountView {
  snapshot: AccountSnapshot;
  name: string;
  color: CardColor;
  icon: AccountIcon;
  visible: boolean;
  status: string;
  plan: string | null;
  main: LimitWindow | null;
  windows: LimitWindow[];
}

export type GroupMember = { id: AccountID; name: string; account: AccountView | null };
export type UsageAccountTile =
  | { id: string; kind: "account"; account: AccountView }
  | { id: string; kind: "group"; group: AccountGroup; members: GroupMember[] };

export const accountTileId = (id: AccountID) => `account:${id}`;
export const accountGroupTileId = (id: string) => `group:${id}`;

export function fallbackAccountName(account: AccountSnapshot): string {
  return account.account.label?.trim() || (isLocal(account) ? "Local account" : "Connected account");
}

export function isLocal({ account }: AccountSnapshot): boolean {
  return account.sourceID === `local.${account.provider}`;
}

function isVisible(settings: Settings, id: AccountID): boolean {
  const provider = PROVIDERS.find((p) => id.startsWith(`${p}/`));
  return settings.accountSettings.preferences[id]?.showsInPanel ?? !(provider && settings.panelHidden.includes(provider));
}

export function accountStatus({ state }: AccountSnapshot): string {
  switch (state.state) {
    case "loading": return "Checking limits";
    case "signedOut": return "Signed out";
    case "failed": return state.last ? "Limits may be outdated" : "Limits unavailable";
    case "loaded": return state.limits.windows.length ? "Connected" : "No limits reported";
  }
}

export function accountViews(snap: Snapshot): AccountView[] {
  const order = orderedProviders(snap);
  return Object.values(snap.accounts)
    .filter((snapshot): snapshot is AccountSnapshot => snapshot != null)
    .sort((a, b) => order.indexOf(a.account.provider) - order.indexOf(b.account.provider))
    .map((snapshot) => {
      const { id, provider } = snapshot.account;
      const pref = snap.settings.accountSettings.preferences[id];
      const limits = limitsOf(snapshot.state);
      const main = limits ? pickWindow(pref?.cardWindow ?? cardWindowId(snap.settings, provider), limits) : null;
      return {
        snapshot,
        name: pref?.label?.trim() || fallbackAccountName(snapshot),
        color: pref?.color ?? snap.settings.cardColors[provider] ?? BRAND[provider],
        icon: pref?.icon ?? "default",
        visible: isVisible(snap.settings, id),
        status: accountStatus(snapshot),
        plan: limits?.plan ?? null,
        main,
        windows: limits && main ? [main, ...cardSecondaries(limits.windows, main, pref?.hiddenCardWindows ?? hiddenCardWindows(snap.settings, provider))] : [],
      };
    });
}

export function missingAccountName(settings: Settings, id: AccountID): string {
  const label = settings.accountSettings.preferences[id]?.label?.trim();
  const provider = PROVIDERS.find((p) => id.startsWith(`${p}/`));
  return label || (provider ? `${PROVIDER_NAME[provider]} account` : "Account");
}

/** Leave untouched local cards on the existing provider layout, including their arrange controls. */
export function usageAccountTiles(snap: Snapshot) {
  const accounts = accountViews(snap);
  const byId = new Map(accounts.map((account) => [account.snapshot.account.id, account]));
  const grouped = new Set<AccountID>();
  const replacedProviders = new Set<ProviderId>();
  const visibleCounts = new Map<ProviderId, number>();
  const tiles: UsageAccountTile[] = [];

  for (const { snapshot, visible } of accounts) {
    const { provider } = snapshot.account;
    if (visible) visibleCounts.set(provider, (visibleCounts.get(provider) ?? 0) + 1);
  }

  for (const group of snap.settings.accountSettings.groups) {
    for (const id of group.accountIDs) grouped.add(id);
    const members = [...new Set(group.accountIDs)].filter((id) => isVisible(snap.settings, id)).map((id) => {
      const account = byId.get(id) ?? null;
      return { id, name: account?.name ?? missingAccountName(snap.settings, id), account };
    });
    if (members.some((member) => member.account)) {
      tiles.push({ id: accountGroupTileId(group.id), kind: "group", group, members });
    }
  }

  for (const account of accounts) {
    const { id, provider, lastUsedAt } = account.snapshot.account;
    const pref = snap.settings.accountSettings.preferences[id];
    const assigned = grouped.has(id);
    const customized = pref?.label?.trim() || pref?.color || (pref?.icon && pref.icon !== "default")
      || pref?.showsInPanel != null || pref?.cardWindow != null || pref?.hiddenCardWindows != null || lastUsedAt != null;
    const hasPeers = (visibleCounts.get(provider) ?? 0) > Number(account.visible);
    if (isLocal(account.snapshot)) {
      if (!assigned && !customized && !hasPeers) continue;
      replacedProviders.add(provider);
    }
    if (account.visible && !assigned) tiles.push({ id: accountTileId(id), kind: "account", account });
  }
  return { tiles, replacedProviders, hasAccounts: accounts.length > 0 };
}

/** Count accounts with room in their main provider limits. Cached or expired windows cannot confirm availability. */
export function groupAvailability(members: GroupMember[], now: number) {
  const counts = { ready: 0, atLimit: 0, signedOut: 0, unknown: 0 };
  for (const { account } of members) {
    const state = account?.snapshot.state;
    if (state?.state === "signedOut") {
      counts.signedOut++;
    } else if (state?.state !== "loaded") {
      counts.unknown++;
    } else {
      const main = state.limits.windows.filter((window) => !window.minor);
      // Cursor's API and Auto buckets can run out while its total plan still has room.
      const total = state.limits.provider === "cursor" ? main.find((window) => window.id === "total") : null;
      const limits = total ? [total] : main;
      const current = limits.filter((window) => Number.isFinite(window.percent) && (window.resetsAt == null || window.resetsAt > now));
      if (current.some((window) => remaining(window.percent) === 0)) counts.atLimit++;
      else if (current.length && current.length === limits.length) counts.ready++;
      else counts.unknown++;
    }
  }
  return counts;
}
