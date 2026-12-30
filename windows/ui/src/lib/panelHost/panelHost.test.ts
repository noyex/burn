import { describe, expect, it } from "vitest";
import { accountGroupTileId, accountTileId } from "../accountTiles";
import { demoSnapshot } from "../demo";
import {
  createLayoutEditorController,
  createLocalStorageLayoutAdapter,
  createMemoryLayoutAdapter,
  loadLayoutState,
  sanitizeClickAction,
} from "../layoutEditor";
import { resolveScopedLook } from "../themeScope.svelte";
import { compileDraftToLook, updateScopeLayer, type ThemeDocument } from "../themeStudio";
import {
  buildLivePanelCatalog,
  buildThemeStudioScopeCatalog,
  canonicalAccountWidgetId,
  canonicalGroupWidgetId,
  createInitialPanelDocument,
  friendlyWidgetLabel,
  reconcileSnapshotWithDocument,
  resolveLiveWidgetDatum,
  resolveProfileThemeId,
  resolveScreenScope,
  resolveWidgetFullScope,
  resolveWidgetInstanceScope,
  syncSettingsChangeToDocument,
} from "./index";

describe("panelHost migration, scopes, accounts, and persistence", () => {
  it("uses the latest spending snapshot even when the catalog is reused", () => {
    let snap = demoSnapshot(null);
    const doc = createInitialPanelDocument(snap);
    const widget = doc.profiles[0].screens.flatMap((screen) => screen.widgets)
      .find((widget) => widget.id === "w-usage-spend")!;
    const catalog = buildLivePanelCatalog(snap, doc, { currentSnapshot: () => snap });
    const before = catalog.resolvePreviewDatum!(widget);
    snap = { ...snap, usage: { ...snap.usage!, cost: snap.usage!.cost + 50 } };
    const after = catalog.resolvePreviewDatum!(widget);
    expect(after.primaryValue).not.toBe(before.primaryValue);
    expect(after).toEqual(resolveLiveWidgetDatum(widget, snap));
  });

  it("migrates legacy Windows settings without loss while preserving default Usage and Shelf", () => {
    const snap = demoSnapshot(null);
    snap.settings.panelHidden = ["cursor"];
    snap.settings.cardColors = { claude: "sky", codex: "lavender" };
    snap.settings.cardWindows = { claude: "week" };
    snap.settings.cardSizes = { claude: "l", codex: "m" };
    snap.settings.showsSpending = true;
    snap.settings.shelfExpanded = true;
    snap.settings.shelfRetentionDays = 30;
    snap.settings.tab = "usage";

    const doc = createInitialPanelDocument(snap);
    const profile = doc.profiles[0];

    expect(profile.activeScreenId).toBe("screen-usage");
    expect(profile.screens.map((s) => s.id)).toEqual([
      "screen-dashboard",
      "screen-usage",
      "screen-system",
      "screen-shelf",
    ]);

    const usage = profile.screens.find((s) => s.id === "screen-usage")!;
    const claude = usage.widgets.find((w) => w.id === "w-usage-provider-claude")!;
    const codex = usage.widgets.find((w) => w.id === "w-usage-provider-codex")!;
    const cursor = usage.widgets.find((w) => w.id === "w-usage-provider-cursor")!;
    const spend = usage.widgets.find((w) => w.id === "w-usage-spend")!;
    const shelf = profile.screens.find((s) => s.id === "screen-shelf")!;

    expect(claude.themeRef?.surfaceToken).toBe("sky");
    expect(claude.source.scope).toBe("week");
    expect(claude.frame.w).toBe(12);
    expect(codex.themeRef?.surfaceToken).toBe("lavender");
    expect(cursor.hidden).toBe(true);
    expect(spend.hidden).toBe(false);
    expect(spend.frame.h).toBe(3);
    expect(shelf.shelf?.expanded).toBe(true);
    expect(shelf.shelf?.retentionDays).toBe(30);

    // Shelf tab preference is also preserved when legacy tab was "shelf".
    const shelfSnap = demoSnapshot(null);
    shelfSnap.settings.tab = "shelf";
    expect(createInitialPanelDocument(shelfSnap).profiles[0].activeScreenId).toBe("screen-shelf");
  });

  it("preserves legacy PR #52 theme scopes via fallback without rewriting user themes, while keeping duplicates independent", () => {
    const snap = demoSnapshot(null);
    const initial = createInitialPanelDocument(snap);
    const ctrl = createLayoutEditorController({
      initialDocument: initial,
      baselineDocument: initial,
      persistence: createMemoryLayoutAdapter(),
      catalog: buildLivePanelCatalog(snap, initial),
    });

    // Legacy user theme written before Burn 2.0 using `usage`, `provider-card`, `codex`, `spend`.
    const legacyUserTheme: ThemeDocument = {
      name: "Legacy User Theme",
      shape: { radius: 14 },
      overrides: {
        screens: {
          usage: { shape: { radius: 8 } },
        },
        "widget-types": {
          "provider-card": { meters: { style: "ring" } },
        },
        "widget-instances": {
          codex: { colors: { mono: "#1122FF" }, shape: { radius: 4 } },
          spend: { colors: { accent: "#00AA55" } },
        },
      },
    };
    const originalThemeJson = JSON.stringify(legacyUserTheme);
    const look = compileDraftToLook(legacyUserTheme);

    // Duplicate the original Codex widget to create an independent tile.
    const dupId = ctrl.duplicateWidget("w-usage-provider-codex");
    expect(dupId).toBeTruthy();
    expect(dupId).not.toBe("w-usage-provider-codex");

    const usageScreen = ctrl.activeScreen;
    const origCodex = usageScreen.widgets.find((w) => w.id === "w-usage-provider-codex")!;
    const dupCodex = usageScreen.widgets.find((w) => w.id === dupId)!;
    const origSpend = usageScreen.widgets.find((w) => w.id === "w-usage-spend")!;

    // Original converted Codex inherits legacy `usage` < `provider-card` < `codex`.
    const origRes = resolveScopedLook(look, resolveWidgetFullScope(usageScreen, origCodex));
    expect(origRes.look.radius).toBe(4);
    expect(origRes.look.light["mono"]).toBe("#1122FF");
    expect(origRes.look.meters.style).toBe("ring");
    expect(origRes.origins["shape.radius"]).toBe("widget-instance:codex");

    // Original converted Spend inherits legacy `spend`.
    const spendRes = resolveScopedLook(look, resolveWidgetFullScope(usageScreen, origSpend));
    expect(spendRes.look.light["accent"]).toBe("#00AA55");

    // Duplicated Codex inherits screen (`usage` -> radius 8) & widget-type (`provider-card` -> ring),
    // but does NOT inherit legacy instance `codex`!
    const dupScope = resolveWidgetFullScope(usageScreen, dupCodex);
    expect(dupScope.widgetInstance).toBe(dupId);
    expect(dupScope.widgetInstanceFallback).toBeUndefined();
    const dupRes = resolveScopedLook(look, dupScope);
    expect(dupRes.look.radius).toBe(8);
    expect(dupRes.look.light["mono"]).toBeUndefined();
    expect(dupRes.look.meters.style).toBe("ring");

    // Editing duplicate's instance scope in Studio affects ONLY the duplicate, never the original.
    const editedTheme = updateScopeLayer(legacyUserTheme, { kind: "widget-instance", id: dupId! }, (layer) => {
      layer.colors = { mono: "#FF3366" };
      layer.shape = { radius: 2 };
    });
    const editedLook = compileDraftToLook(editedTheme);

    const origAfter = resolveScopedLook(editedLook, resolveWidgetFullScope(usageScreen, origCodex));
    const dupAfter = resolveScopedLook(editedLook, resolveWidgetFullScope(usageScreen, dupCodex));
    expect(origAfter.look.light["mono"]).toBe("#1122FF");
    expect(origAfter.look.radius).toBe(4);
    expect(dupAfter.look.light["mono"]).toBe("#FF3366");
    expect(dupAfter.look.radius).toBe(2);

    // User's original theme object was never mutated or rewritten.
    expect(JSON.stringify(legacyUserTheme)).toBe(originalThemeJson);

    // Duplicated screens also get independent scopes without legacy `usage` fallback.
    const dupScreenId = ctrl.duplicateScreen("screen-usage")!;
    const dupScreen = ctrl.screens.find((s) => s.id === dupScreenId)!;
    expect(resolveScreenScope(dupScreen)).toEqual({ screen: dupScreenId });
  });

  it("integrates real #57 account groups and individual accounts in catalog, Usage, Dashboard, rename, offline, and duplicates", () => {
    const snap = demoSnapshot("accounts");
    const group = snap.settings.accountSettings.groups[0];
    const localCodex = Object.values(snap.accounts).find((a) => a?.account.sourceID === "local.codex")!;
    const catalog = buildLivePanelCatalog(snap);

    // Live catalog exposes real accounts and groups, never fake synthetic IDs.
    expect(catalog.sources.some((s) => s.targetId === "claude-work" || s.targetId === "all-coding")).toBe(false);
    expect(catalog.sources.some((s) => s.domain === "accountGroup" && s.targetId === group.id)).toBe(true);
    expect(catalog.sources.some((s) => s.domain === "account" && s.targetId === localCodex.account.id)).toBe(true);
    expect(catalog.templates.some((t) => t.category === "Accounts" && t.source.targetId === group.id)).toBe(true);
    expect(
      catalog.templates.some((t) => t.category === "Accounts" && t.source.targetId === localCodex.account.id),
    ).toBe(true);

    const initial = createInitialPanelDocument(snap);
    const ctrl = createLayoutEditorController({
      initialDocument: initial,
      baselineDocument: initial,
      persistence: createMemoryLayoutAdapter(),
      catalog: buildLivePanelCatalog(snap, initial),
    });

    // Usage and Dashboard both include real account group and standalone account widgets, replacing local Claude/Codex.
    const usage = ctrl.screens.find((s) => s.id === "screen-usage")!;
    const dashboard = ctrl.screens.find((s) => s.id === "screen-dashboard")!;
    const groupWidgetId = canonicalGroupWidgetId(group.id, "usage");
    const accountWidgetId = canonicalAccountWidgetId(localCodex.account.id, "usage");

    const usageGroup = usage.widgets.find((w) => w.id === groupWidgetId)!;
    const usageAccount = usage.widgets.find((w) => w.id === accountWidgetId)!;
    expect(usageGroup).toBeDefined();
    expect(usageAccount).toBeDefined();
    expect(usage.widgets.find((w) => w.id === "w-usage-provider-claude")?.hidden).toBe(true);
    expect(usage.widgets.find((w) => w.id === "w-usage-provider-codex")?.hidden).toBe(true);
    expect(dashboard.widgets.some((w) => w.source.domain === "accountGroup" && w.source.targetId === group.id)).toBe(
      true,
    );

    // Original account/group tiles preserve legacy #57 fallback IDs; duplicates are independent.
    expect(resolveWidgetInstanceScope(usageGroup)).toEqual({
      widgetInstance: groupWidgetId,
      widgetInstanceFallback: accountGroupTileId(group.id),
    });
    expect(resolveWidgetInstanceScope(usageAccount)).toEqual({
      widgetInstance: accountWidgetId,
      widgetInstanceFallback: accountTileId(localCodex.account.id),
    });

    // Move group tile to a custom position, then duplicate it and customize only the duplicate.
    ctrl.moveWidget(groupWidgetId, 0, 2);
    const movedFrame = { ...ctrl.activeScreen.widgets.find((w) => w.id === groupWidgetId)!.frame };
    const dupGroupId = ctrl.duplicateWidget(groupWidgetId)!;
    expect(dupGroupId).not.toBe(groupWidgetId);
    expect(resolveWidgetInstanceScope(ctrl.activeScreen.widgets.find((w) => w.id === dupGroupId)!)).toEqual({
      widgetInstance: dupGroupId,
    });
    ctrl.updateWidgetConfig(dupGroupId, {
      title: "Team Compact View",
      customTitle: true,
      metric: "compact",
      surfaceToken: "lavender",
      customSurfaceToken: true,
    });

    // Rename the group and standalone account in account management, then reconcile.
    const renamedSnap = structuredClone(snap);
    renamedSnap.settings.accountSettings.groups[0].name = "Core Engineering";
    renamedSnap.settings.accountSettings.preferences[localCodex.account.id] = {
      label: "Main Codex Seat",
      color: "coral",
      icon: "star",
    };

    ctrl.reconcileDocument((doc) => reconcileSnapshotWithDocument(doc, renamedSnap));
    ctrl.setCatalog(buildLivePanelCatalog(renamedSnap, ctrl.document));

    const afterRenameGroup = ctrl.activeScreen.widgets.find((w) => w.id === groupWidgetId)!;
    const afterRenameDup = ctrl.activeScreen.widgets.find((w) => w.id === dupGroupId)!;
    const afterRenameAcc = ctrl.activeScreen.widgets.find((w) => w.id === accountWidgetId)!;

    // Placement and IDs are preserved; live name updates on original while duplicate keeps custom title/style.
    expect(afterRenameGroup.frame).toEqual(movedFrame);
    expect(friendlyWidgetLabel(afterRenameGroup, renamedSnap)).toBe("Core Engineering");
    expect(friendlyWidgetLabel(afterRenameDup, renamedSnap)).toBe("Team Compact View");
    expect(afterRenameDup.source.scope).toBe("compact");
    expect(afterRenameDup.themeRef?.surfaceToken).toBe("lavender");
    expect(friendlyWidgetLabel(afterRenameAcc, renamedSnap)).toBe("Main Codex Seat");

    // Take standalone account and group members offline: widgets MUST stay in place with offline state.
    const offlineSnap = structuredClone(renamedSnap);
    delete offlineSnap.accounts[localCodex.account.id];
    const [firstMemberId] = offlineSnap.settings.accountSettings.groups[0].accountIDs;
    delete offlineSnap.accounts[firstMemberId];

    ctrl.reconcileDocument((doc) => reconcileSnapshotWithDocument(doc, offlineSnap));
    ctrl.setCatalog(buildLivePanelCatalog(offlineSnap, ctrl.document));

    const offlineAccWidget = ctrl.activeScreen.widgets.find((w) => w.id === accountWidgetId)!;
    const offlineGroupWidget = ctrl.activeScreen.widgets.find((w) => w.id === groupWidgetId)!;
    expect(offlineAccWidget).toBeDefined();
    expect(offlineGroupWidget.frame).toEqual(movedFrame);
    expect(resolveLiveWidgetDatum(offlineAccWidget, offlineSnap).badge).toBe("Offline");
    expect(
      ctrl.catalog.sources.some((s) => s.domain === "account" && s.targetId === localCodex.account.id),
    ).toBe(true);
  });

  it("supports duplicate edits, undo, reset, profile themes, friendly Studio catalog, and reopen persistence", () => {
    const snap = demoSnapshot(null);
    const store = new Map<string, string>();
    const fakeStorage = {
      getItem: (k: string) => store.get(k) ?? null,
      setItem: (k: string, v: string) => {
        store.set(k, v);
      },
      removeItem: (k: string) => {
        store.delete(k);
      },
    };
    const adapter = createLocalStorageLayoutAdapter("burn.test.reopen", fakeStorage);
    const initial = createInitialPanelDocument(snap);

    const ctrl = createLayoutEditorController({
      initialDocument: initial,
      baselineDocument: initial,
      persistence: adapter,
      catalog: buildLivePanelCatalog(snap, initial),
    });

    // Duplicate Claude card, customize duplicate, adjust panel width, bind a profile theme.
    const dupClaudeId = ctrl.duplicateWidget("w-usage-provider-claude")!;
    ctrl.updateWidgetConfig(dupClaudeId, { surfaceToken: "sky", customSurfaceToken: true, metric: "week" });
    ctrl.setPanelWidth(440);
    const workProfileId = ctrl.addProfile("Work", { cloneActive: true, activate: true })!;
    ctrl.setProfileTheme(workProfileId, { themeId: "circuit" });
    expect(resolveProfileThemeId(ctrl.activeProfile, "aurora")).toBe("circuit");

    // Friendly Studio scope catalog disambiguates duplicate tiles cleanly.
    ctrl.switchProfile("profile-default");
    const scopeCatalog = buildThemeStudioScopeCatalog(ctrl.document, snap);
    const claudeEntries = scopeCatalog.widgetInstances.filter((o) => o.label.startsWith("Claude"));
    expect(claudeEntries.some((o) => o.label === "Claude (Usage)")).toBe(true);
    expect(claudeEntries.some((o) => o.label === "Claude #2 (Usage)")).toBe(true);
    expect(scopeCatalog.screens.map((s) => s.label)).toContain("Dashboard");
    expect(scopeCatalog.screens.map((s) => s.label)).toContain("Usage");

    // Undo and reset work cleanly.
    ctrl.switchProfile(workProfileId);
    expect(ctrl.activeProfile.themeRef?.themeId).toBe("circuit");
    ctrl.resetActiveScreen();
    expect(ctrl.canUndo).toBe(true);
    ctrl.undo();

    // Simulate panel reopen from persisted storage.
    const reloaded = loadLayoutState({ adapter });
    expect(reloaded.diagnostics.source).toBe("persisted");
    expect(reloaded.preferences.panelWidth).toBe(440);
    expect(reloaded.document.profiles.some((p) => p.id === workProfileId && p.themeRef?.themeId === "circuit")).toBe(
      true,
    );
    const defaultUsage = reloaded.document.profiles
      .find((p) => p.id === "profile-default")!
      .screens.find((s) => s.id === "screen-usage")!;
    const reopenedDup = defaultUsage.widgets.find((w) => w.id === dupClaudeId)!;
    expect(reopenedDup).toBeDefined();
    expect(reopenedDup.themeRef?.surfaceToken).toBe("sky");
    expect(reopenedDup.source.scope).toBe("week");
  });

  it("uses real data only (no fake System or Proxy metrics) and syncs SettingsView changes safely", () => {
    const snap = demoSnapshot(null);
    const initial = createInitialPanelDocument(snap);
    const dashboardScreen = initial.profiles[0].screens.find((s) => s.id === "screen-dashboard")!;
    const systemScreen = initial.profiles[0].screens.find((s) => s.id === "screen-system")!;
    const cpuWidget = systemScreen.widgets.find((w) => w.id === "w-system-cpu")!;

    // Dashboard includes real System overview tile, and System screen includes all 6 live widgets.
    expect(dashboardScreen.widgets.some((w) => w.id === "w-dashboard-system" && w.source.targetId === "overview")).toBe(
      true,
    );
    expect(systemScreen.widgets.map((w) => w.id)).toEqual([
      "w-system-disk",
      "w-system-cpu",
      "w-system-memory",
      "w-system-battery",
      "w-system-network",
      "w-system-apps",
    ]);

    // Live catalog exposes all native system sources and keeps CLI Proxy honest/unwired.
    const catalog = buildLivePanelCatalog(snap, initial);
    const sysTargets = catalog.sources.filter((s) => s.domain === "system").map((s) => s.targetId);
    expect(sysTargets).toEqual(["overview", "disk", "cpu", "memory", "battery", "network", "apps"]);

    // Without an external provider, System & Proxy return honest unavailable states, never fake percentages.
    const noProviderDatum = resolveLiveWidgetDatum(cpuWidget, snap);
    expect(noProviderDatum.primaryValue).toBe("--");
    expect(noProviderDatum.progress).toBeUndefined();

    // When an external host telemetry provider IS plugged in, it renders live data seamlessly.
    const liveDatum = resolveLiveWidgetDatum(cpuWidget, snap, {
      resolveSystemMetric: (target) =>
        target === "cpu" ? { primaryValue: "27%", primaryLabel: "CPU load", progress: 27 } : null,
    });
    expect(liveDatum.primaryValue).toBe("27%");
    expect(liveDatum.progress).toBe(27);

    // SettingsView toggles sync to canonical widgets without breaking duplicates.
    const nextSettings = structuredClone(snap.settings);
    nextSettings.showsSpending = false;
    nextSettings.cardColors.claude = "mono";
    const syncedDoc = syncSettingsChangeToDocument(initial, snap.settings, nextSettings);
    const syncedUsage = syncedDoc.profiles[0].screens.find((s) => s.id === "screen-usage")!;
    expect(syncedUsage.widgets.find((w) => w.id === "w-usage-spend")?.hidden).toBe(true);
    expect(syncedUsage.widgets.find((w) => w.id === "w-usage-provider-claude")?.themeRef?.surfaceToken).toBe("mono");

    // Safe click action allowlist includes "accounts" settings and blocks unsafe targets.
    expect(sanitizeClickAction({ clickActionType: "openSettings", clickActionTarget: "accounts" })).toEqual({
      type: "openSettings",
      target: "accounts",
    });
    expect(sanitizeClickAction({ clickActionType: "exec", clickActionTarget: "cmd.exe" })).toEqual({
      type: "none",
    });
  });
});
