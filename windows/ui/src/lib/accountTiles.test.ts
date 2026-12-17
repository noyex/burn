import { describe, expect, it } from "vitest";
import { accountGroupTileId, accountTileId, groupAvailability, usageAccountTiles } from "./accountTiles";
import { demoSnapshot } from "./demo";
import type { AccountSnapshot } from "./types";

describe("Usage account tiles", () => {
  it("keeps the existing provider layout for untouched local accounts", () => {
    const result = usageAccountTiles(demoSnapshot(null));
    expect(result.tiles).toEqual([]);
    expect(result.replacedProviders.size).toBe(0);
    expect(result.hasAccounts).toBe(true);
  });

  it("projects a named subset, preserving a standalone account from the same provider", () => {
    const snap = demoSnapshot("accounts");
    const localCodex = Object.values(snap.accounts).find((s) => s?.account.sourceID === "local.codex")!;
    const group = snap.settings.accountSettings.groups[0];
    const result = usageAccountTiles(snap);
    expect(result.tiles.map((tile) => tile.id)).toEqual([accountGroupTileId(group.id), accountTileId(localCodex.account.id)]);
    expect(result.replacedProviders).toEqual(new Set(["claude", "codex"]));
    const tile = result.tiles[0];
    expect(tile.kind === "group" && tile.members.map((member) => member.name)).toEqual(["Workspace", "Studio", "Sandbox"]);
    expect(tile.kind === "group" && groupAvailability(tile.members, Date.now())).toEqual({ ready: 2, atLimit: 1, signedOut: 0, unknown: 0 });
  });

  it("preserves offline membership, ignores duplicate members and respects visibility overrides", () => {
    const snap = demoSnapshot("accounts");
    const group = snap.settings.accountSettings.groups[0];
    const [work, studio, lab] = group.accountIDs;
    group.accountIDs.push(work, "codex/old/account");
    snap.settings.panelHidden = ["claude"];
    snap.settings.accountSettings.preferences[lab] = { showsInPanel: false };
    snap.settings.accountSettings.preferences[studio]!.showsInPanel = true;
    const tile = usageAccountTiles(snap).tiles[0];
    expect(tile.kind === "group" && tile.members.map((member) => [member.id, member.account != null]))
      .toEqual([[work, true], [studio, true], ["codex/old/account", false]]);
    expect(tile.kind === "group" && groupAvailability(tile.members, Date.now()).unknown).toBe(1);
  });

  it("shows sources without a local account and never counts stale or signed-out limits as ready", () => {
    const snap = demoSnapshot("accounts");
    const group = snap.settings.accountSettings.groups[0];
    const [work, studio, lab] = group.accountIDs;
    const workspace = snap.accounts[work]!;
    const studioSnapshot = snap.accounts[studio]!;
    const sandbox = snap.accounts[lab]!;
    const expired: AccountSnapshot = {
      ...workspace,
      account: { ...workspace.account, id: "codex/expired/example" },
      state: workspace.state.state === "loaded" ? { state: "loaded", limits: {
        ...workspace.state.limits,
        windows: workspace.state.limits.windows.map((w) => ({ ...w, resetsAt: 1 })),
      } } : workspace.state,
    };
    group.accountIDs.push(expired.account.id);
    snap.accounts = {
      [work]: { ...workspace, state: { state: "failed", message: "Offline", last: workspace.state.state === "loaded" ? workspace.state.limits : null } },
      [studio]: { ...studioSnapshot, state: { state: "loading" } },
      [lab]: { ...sandbox, state: { state: "signedOut" } },
      [expired.account.id]: expired,
    };
    snap.connected = [];
    snap.limits = {};
    const result = usageAccountTiles(snap);
    expect(result.hasAccounts).toBe(true);
    const tile = result.tiles[0];
    expect(tile.kind === "group" && groupAvailability(tile.members, 10)).toEqual({ ready: 0, atLimit: 0, signedOut: 1, unknown: 3 });
  });

  it("promotes a customized local account to an account tile while leaving other local providers intact", () => {
    const snap = demoSnapshot(null);
    const localClaude = Object.values(snap.accounts).find((s) => s?.account.sourceID === "local.claude")!;
    snap.settings.accountSettings.preferences[localClaude.account.id] = { label: "Personal Claude", color: "sky", icon: "star" };
    const result = usageAccountTiles(snap);
    expect(result.replacedProviders).toEqual(new Set(["claude"]));
    expect(result.tiles.map((tile) => tile.id)).toEqual([accountTileId(localClaude.account.id)]);
    const tile = result.tiles[0];
    expect(tile.kind === "account" && tile.account.name).toBe("Personal Claude");
    expect(tile.kind === "account" && tile.account.color).toBe("sky");
    expect(tile.kind === "account" && tile.account.icon).toBe("star");
  });
});
