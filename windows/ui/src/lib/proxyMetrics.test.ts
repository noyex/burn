import { describe, expect, it } from "vitest";
import { demoSnapshot } from "./demo";
import {
  buildLivePanelCatalog,
  createInitialPanelDocument,
  reconcileSnapshotWithDocument,
  resolveGroupMembers,
  resolveLiveWidgetDatum,
  type PanelExternalDataProvider,
} from "./panelHost";
import { resolveProxyStatusReading } from "./proxyMetrics";
import type { ProxyView, Snapshot } from "./types";

const hex = (value: string) =>
  Array.from(new TextEncoder().encode(value), (byte) => byte.toString(16).padStart(2, "0")).join("");

function makeProxyView(overrides: Partial<ProxyView> = {}): ProxyView {
  return {
    endpoint: "http://127.0.0.1:8317",
    status: "connected",
    version: "8.1.28",
    message: null,
    accounts: [
      {
        key: "codex-work",
        label: "Codex Work",
        provider: "codex",
        status: "Active",
        disabled: false,
        requiresSignIn: false,
        priority: 1,
        weight: 2,
      },
      {
        key: "codex-side",
        label: "Codex Side",
        provider: "codex",
        status: "Cooling down",
        disabled: false,
        requiresSignIn: false,
        priority: 2,
        weight: 1,
      },
    ],
    otherAccounts: 1,
    managed: false,
    ...overrides,
  };
}

describe("resolveProxyStatusReading", () => {
  it("returns null when no cached view exists or target is unknown (no placeholder metrics)", () => {
    expect(resolveProxyStatusReading(null, "local-router", "health")).toBeNull();
    expect(resolveProxyStatusReading(undefined, "local", "accounts")).toBeNull();
    expect(resolveProxyStatusReading(makeProxyView(), "other-target", "health")).toBeNull();
  });

  it("formats connected state for both Windows (local-router) and macOS (local) targets", () => {
    const view = makeProxyView();
    const health = resolveProxyStatusReading(view, "local-router", "health");
    expect(health).toMatchObject({
      primaryValue: "1/2",
      primaryLabel: "1 active · 1 cooling down · +1 other",
      secondaryValue: "127.0.0.1:8317",
      badge: "v8.1.28",
      progress: 50,
      status: "normal",
      available: true,
    });

    const accounts = resolveProxyStatusReading(view, "local", "accounts");
    expect(accounts?.primaryValue).toBe("1/2");
    expect(accounts?.primaryLabel).toBe("Proxy accounts active");
  });

  it("maps every non-connected onboarding and error status honestly", () => {
    expect(resolveProxyStatusReading(makeProxyView({ status: "needsKey", accounts: [] }), "local-router")?.primaryValue).toBe(
      "Key needed",
    );
    expect(resolveProxyStatusReading(makeProxyView({ status: "keyRejected", accounts: [] }), "local-router")?.primaryValue).toBe(
      "Rejected",
    );
    expect(resolveProxyStatusReading(makeProxyView({ status: "locked", accounts: [] }), "local-router")?.primaryValue).toBe(
      "Locked",
    );
    expect(resolveProxyStatusReading(makeProxyView({ status: "managementOff", accounts: [] }), "local-router")?.primaryValue).toBe(
      "Off",
    );
    expect(resolveProxyStatusReading(makeProxyView({ status: "starting", accounts: [] }), "local-router")?.primaryValue).toBe(
      "Starting",
    );
    expect(resolveProxyStatusReading(makeProxyView({ status: "notRunning", accounts: [], endpoint: null }), "local-router")).toMatchObject({
      primaryValue: "Offline",
      primaryLabel: "CLIProxyAPI not running",
      available: false,
    });
    expect(
      resolveProxyStatusReading(makeProxyView({ status: "error", accounts: [], message: "Timed out" }), "local-router")?.primaryLabel,
    ).toBe("Timed out");
  });
});

describe("CLIProxyAPI grid integration: onboarding, grouped Codex tile, and offline reopen", () => {
  it("wires cached proxy status via PanelExternalDataProvider and keeps grouped Codex tile offline after reopen", () => {
    const now = Date.now();
    const workId = `codex/${hex("cliproxy")}/${hex("codex-work")}`;
    const sideId = `codex/${hex("cliproxy")}/${hex("codex-side")}`;

    // 1. Connected onboarding state with two Codex proxy accounts in one combined group.
    const base = demoSnapshot(null);
    const connectedProxy = makeProxyView();
    const connectedSnap: Snapshot = {
      ...base,
      proxy: connectedProxy,
      accounts: {
        ...base.accounts,
        [workId]: {
          account: { id: workId, sourceID: "cliproxy", provider: "codex", label: "Codex Work" },
          state: {
            state: "loaded",
            limits: {
              provider: "codex",
              plan: "Pro",
              fetchedAt: now,
              windows: [{ id: "5h", label: "5h", percent: 25, resetsAt: now + 3_600_000, minor: false }],
            },
          },
        },
        [sideId]: {
          account: { id: sideId, sourceID: "cliproxy", provider: "codex", label: "Codex Side" },
          state: {
            state: "loaded",
            limits: {
              provider: "codex",
              plan: "Plus",
              fetchedAt: now,
              windows: [{ id: "5h", label: "5h", percent: 100, resetsAt: now + 3_600_000, minor: false }],
            },
          },
        },
      },
      settings: {
        ...base.settings,
        accountSettings: {
          preferences: {
            [workId]: { label: "Codex Work", color: "sky", icon: "briefcase" },
            [sideId]: { label: "Codex Side", color: "coral", icon: "person" },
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

    const makeHostData = (snap: Snapshot): PanelExternalDataProvider => ({
      resolveProxyStatus: (targetId, scope) => resolveProxyStatusReading(snap.proxy, targetId, scope),
    });

    const doc = createInitialPanelDocument(connectedSnap);
    const usage = doc.profiles[0].screens.find((s) => s.id === "screen-usage")!;
    const groupWidget = usage.widgets.find(
      (w) => w.source.domain === "accountGroup" && w.source.targetId === "codex-team",
    );
    expect(groupWidget).toBeDefined();

    // Place a CLIProxyAPI widget on Usage and check live resolution through PanelExternalDataProvider.
    const proxyWidget = {
      id: "w-usage-proxy",
      kind: "proxyStatus" as const,
      title: "CLIProxyAPI",
      source: { domain: "proxy" as const, targetId: "local-router", scope: "health" },
      frame: { x: 0, y: 10, w: 6, h: 2 },
      hidden: false,
      locked: false,
    };
    usage.widgets.push(proxyWidget);

    const catalog = buildLivePanelCatalog(connectedSnap, doc, makeHostData(connectedSnap));
    expect(catalog.sources.find((s) => s.domain === "proxy")?.description).toContain("1 active");
    expect(resolveLiveWidgetDatum(proxyWidget, connectedSnap, makeHostData(connectedSnap), now)).toMatchObject({
      primaryValue: "1/2",
      badge: "v8.1.28",
    });
    expect(resolveLiveWidgetDatum(groupWidget!, connectedSnap, makeHostData(connectedSnap), now)).toMatchObject({
      primaryValue: "1/2",
      primaryLabel: "Available",
      secondaryValue: "1 at limit",
    });

    // Expanding the group shows both Codex members with live data.
    const liveGroup = connectedSnap.settings.accountSettings.groups[0];
    const expandedOnline = resolveGroupMembers(connectedSnap, liveGroup);
    expect(expandedOnline.map((m) => [m.name, m.account !== null])).toEqual([
      ["Codex Work", true],
      ["Codex Side", true],
    ]);

    // 2. CLIProxyAPI stops and Burn reopens: persisted layout keeps both widgets, members render Offline.
    const offlineAccounts = { ...connectedSnap.accounts };
    delete offlineAccounts[workId];
    delete offlineAccounts[sideId];
    const offlineSnap: Snapshot = {
      ...connectedSnap,
      accounts: offlineAccounts,
      proxy: makeProxyView({ status: "notRunning", endpoint: null, version: null, accounts: [], otherAccounts: 0 }),
    };

    const reopenedDoc = reconcileSnapshotWithDocument(doc, offlineSnap);
    const coldStart = createInitialPanelDocument(offlineSnap);
    expect(coldStart.profiles[0].screens.find((screen) => screen.id === "screen-usage")?.widgets)
      .toContainEqual(expect.objectContaining({ id: groupWidget!.id }));
    const reopenedUsage = reopenedDoc.profiles[0].screens.find((s) => s.id === "screen-usage")!;
    const keptGroup = reopenedUsage.widgets.find((w) => w.id === groupWidget!.id);
    const keptProxy = reopenedUsage.widgets.find((w) => w.id === proxyWidget.id);
    expect(keptGroup).toBeDefined();
    expect(keptProxy).toBeDefined();

    const expandedOffline = resolveGroupMembers(offlineSnap, offlineSnap.settings.accountSettings.groups[0]);
    expect(expandedOffline.map((m) => [m.name, m.account])).toEqual([
      ["Codex Work", null],
      ["Codex Side", null],
    ]);
    expect(resolveLiveWidgetDatum(keptGroup!, offlineSnap, makeHostData(offlineSnap), now)).toMatchObject({
      primaryValue: "0/2",
      primaryLabel: "Available",
    });
    expect(resolveLiveWidgetDatum(keptProxy!, offlineSnap, makeHostData(offlineSnap), now)).toMatchObject({
      primaryValue: "Offline",
      primaryLabel: "CLIProxyAPI not running",
      available: false,
    });
  });
});
