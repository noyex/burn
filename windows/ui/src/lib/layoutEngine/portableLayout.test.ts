import { describe, expect, it } from "vitest";
import defaultMacosRaw from "../../../../../fixtures/layout/default-macos.json?raw";
import defaultWindowsRaw from "../../../../../fixtures/layout/default-windows.json?raw";
import multiProfileStudioRaw from "../../../../../fixtures/layout/multi-profile-studio.json?raw";
import equivalenceScenariosRaw from "../../../../../fixtures/layout/equivalence-scenarios.json?raw";
import {
  DEFAULT_SHELF_SEMANTICS,
  LAYOUT_SCHEMA_VERSION,
  LAYOUT_SOURCE_DOMAINS,
  LayoutError,
  addScreen,
  addWidget,
  applyLayoutChange,
  canRedoLayout,
  canUndoLayout,
  convertLegacyLayout,
  createDefaultLayoutDocument,
  createLayoutHistory,
  decodeLayoutDocument,
  duplicateProfile,
  duplicateScreen,
  duplicateWidget,
  effectiveConstraints,
  encodeLayoutDocument,
  framesIntersect,
  groupWidgets,
  moveGroup,
  moveWidget,
  normalizeLayoutDocument,
  packScreen,
  redoLayout,
  removeProfile,
  removeWidgetsFromGroup,
  renameProfile,
  reorderScreens,
  resetLayoutScreen,
  resetLayoutToBaseline,
  resizeWidget,
  resolveResponsiveLayout,
  resolveThemeReference,
  setWidgetHidden,
  snapshotFromLegacySettings,
  transferWidget,
  undoLayout,
  ungroup,
  updateGroup,
  updateShelfSemantics,
  updateWidget,
  validateLayoutDocument,
  visibleWidgetsInReadingOrder,
  type LayoutDocument,
  type LayoutPlacement,
  type LayoutScreen,
  type LayoutWidget,
  type LegacyLayoutSnapshot,
} from "./index";
import type { Settings } from "../types";

const FIXTURES: Record<string, string> = {
  "default-macos.json": defaultMacosRaw,
  "default-windows.json": defaultWindowsRaw,
  "multi-profile-studio.json": multiProfileStudioRaw,
  "equivalence-scenarios.json": equivalenceScenariosRaw,
};

function loadFixtureText(name: string): string {
  const raw = FIXTURES[name];
  if (raw === undefined) throw new Error(`Unknown fixture: ${name}`);
  return raw;
}

describe("portable layout fixtures & round-trip", () => {
  it("matches generated default documents and round-trips every shared fixture", () => {
    const macExpected = decodeLayoutDocument(loadFixtureText("default-macos.json"));
    const macGenerated = createDefaultLayoutDocument("macos");
    expect(macGenerated).toEqual(macExpected);
    expect(validateLayoutDocument(macGenerated)).toEqual([]);

    const winExpected = decodeLayoutDocument(loadFixtureText("default-windows.json"));
    const winGenerated = createDefaultLayoutDocument("windows");
    expect(winGenerated).toEqual(winExpected);
    expect(validateLayoutDocument(winGenerated)).toEqual([]);

    for (const file of ["default-macos.json", "default-windows.json", "multi-profile-studio.json"]) {
      const raw = loadFixtureText(file);
      const decoded = decodeLayoutDocument(raw);
      expect(validateLayoutDocument(decoded), file).toEqual([]);
      const reencoded = encodeLayoutDocument(decoded, true);
      expect(decodeLayoutDocument(reencoded), file).toEqual(decoded);
      // Canonical JSON output matches the checked-in fixture formatting byte-for-byte (ignoring trailing newline).
      expect(reencoded.trim()).toBe(raw.trim());
    }
  });

  it("covers all opaque source domains, theme cascade, and preserved Shelf semantics", () => {
    const doc = decodeLayoutDocument(loadFixtureText("multi-profile-studio.json"));
    const studio = doc.profiles.find((p) => p.id === "profile-studio")!;
    const command = studio.screens.find((s) => s.id === "screen-command")!;

    const domains = new Set(command.widgets.map((w) => w.source.domain));
    expect(domains).toEqual(new Set(LAYOUT_SOURCE_DOMAINS));

    expect(resolveThemeReference(doc, "profile-studio", "screen-command", "w-provider-claude")).toEqual({
      themeId: "obsidian",
      appearance: "dark",
      surfaceToken: "coral",
    });
    expect(resolveThemeReference(doc, "profile-studio", "screen-command", "w-acct-alpha")).toEqual({
      themeId: "obsidian",
      appearance: "dark",
      surfaceToken: "neutral",
    });

    const shelf = studio.screens.find((s) => s.id === "screen-shelf")!;
    expect(shelf.kind).toBe("shelf");
    expect(shelf.shelf).toEqual({
      expanded: true,
      compactColumns: 2,
      expandedColumns: 4,
      retentionDays: 14,
      captureEnabled: true,
      showFooterActions: true,
    });
    expect(resolveThemeReference(doc, "profile-studio", "screen-shelf")).toEqual({
      themeId: "nyx",
      appearance: "system",
    });
  });

  it("rejects unsupported schema versions and invalid JSON", () => {
    expect(() =>
      decodeLayoutDocument(JSON.stringify({ schemaVersion: 2, documentId: "x", activeProfileId: "p", profiles: [] })),
    ).toThrowError(LayoutError);
    try {
      decodeLayoutDocument(JSON.stringify({ schemaVersion: 0, documentId: "x", activeProfileId: "p", profiles: [] }));
    } catch (err) {
      expect(err).toBeInstanceOf(LayoutError);
      expect((err as LayoutError).code).toBe("unsupportedSchemaVersion");
    }
    try {
      decodeLayoutDocument("{ not json");
    } catch (err) {
      expect(err).toBeInstanceOf(LayoutError);
      expect((err as LayoutError).code).toBe("invalidJSON");
    }
  });
});

describe("12-column packing and responsive projection", () => {
  it("resolves overlaps deterministically under vertical and none packing", () => {
    const widgets: LayoutWidget[] = [
      {
        id: "w-b",
        kind: "providerTile",
        source: { domain: "provider", targetId: "codex" },
        frame: { x: 0, y: 0, w: 6, h: 2 },
        hidden: false,
        locked: false,
      },
      {
        id: "w-a",
        kind: "providerTile",
        source: { domain: "provider", targetId: "claude" },
        frame: { x: 0, y: 0, w: 6, h: 2 },
        hidden: false,
        locked: false,
      },
      {
        id: "w-c",
        kind: "spendSummary",
        source: { domain: "spend", targetId: "summary" },
        frame: { x: 0, y: 6, w: 12, h: 2 },
        hidden: false,
        locked: false,
      },
    ];

    const verticalScreen: LayoutScreen = {
      id: "s-vert",
      name: "Vertical",
      kind: "grid",
      grid: { columns: 12, packing: "vertical", rowUnit: "standard" },
      widgets,
      groups: [],
    };
    const packedVert = packScreen(verticalScreen);
    const vertFrames = Object.fromEntries(packedVert.widgets.map((w) => [w.id, w.frame]));
    expect(vertFrames["w-a"]).toEqual({ x: 0, y: 0, w: 6, h: 2 });
    expect(vertFrames["w-b"]).toEqual({ x: 0, y: 2, w: 6, h: 2 });
    expect(vertFrames["w-c"]).toEqual({ x: 0, y: 4, w: 12, h: 2 });
    expect(packScreen(packedVert)).toEqual(packedVert);

    const freeScreen: LayoutScreen = {
      id: "s-free",
      name: "Free",
      kind: "grid",
      grid: { columns: 12, packing: "none", rowUnit: "standard" },
      widgets,
      groups: [],
    };
    const packedFree = packScreen(freeScreen, ["w-b"]);
    const freeFrames = Object.fromEntries(packedFree.widgets.map((w) => [w.id, w.frame]));
    expect(freeFrames["w-b"]).toEqual({ x: 0, y: 0, w: 6, h: 2 });
    expect(freeFrames["w-a"]).toEqual({ x: 0, y: 2, w: 6, h: 2 });
    expect(freeFrames["w-c"]).toEqual({ x: 0, y: 6, w: 12, h: 2 });
  });

  it("projects responsively across column counts respecting minimum sizes and non-overlap", () => {
    const doc = decodeLayoutDocument(loadFixtureText("multi-profile-studio.json"));
    const command = doc.profiles[0].screens.find((s) => s.id === "screen-command")!;

    for (const cols of [12, 8, 6, 4, 2, 1]) {
      const result = resolveResponsiveLayout(command, cols);
      expect(result.columns).toBe(cols);
      expect(result.hiddenWidgetIds).toEqual(["w-shelf-preview-hidden"]);
      expect(result.placements).toHaveLength(command.widgets.filter((w) => !w.hidden).length);

      for (const p of result.placements) {
        const widget = command.widgets.find((w) => w.id === p.widgetId)!;
        const c = effectiveConstraints(widget);
        expect(p.frame.x).toBeGreaterThanOrEqual(0);
        expect(p.frame.y).toBeGreaterThanOrEqual(0);
        expect(p.frame.x + p.frame.w).toBeLessThanOrEqual(cols);
        expect(p.frame.w).toBeGreaterThanOrEqual(Math.min(c.minW, cols));
        expect(p.frame.h).toBeGreaterThanOrEqual(c.minH);
      }
      for (let i = 0; i < result.placements.length; i += 1) {
        for (let j = i + 1; j < result.placements.length; j += 1) {
          expect(framesIntersect(result.placements[i].frame, result.placements[j].frame)).toBe(false);
        }
      }
    }
  });
});

describe("widget, group, transfer, screen, profile, and history operations", () => {
  it("handles add, resize clamping, duplicate, lock, hide/show", () => {
    let doc = createDefaultLayoutDocument("macos");

    const proxyWidget: LayoutWidget = {
      id: "w-proxy-1",
      kind: "proxyStatus",
      title: "Proxy",
      source: { domain: "proxy", targetId: "local-proxy", scope: "health" },
      frame: { x: 0, y: 0, w: 6, h: 2 },
      constraints: { minW: 4, minH: 2, maxW: 8, maxH: 4 },
      hidden: false,
      locked: false,
    };

    doc = addWidget(doc, "profile-default", "screen-dashboard", proxyWidget, { autoPlace: true });
    expect(doc.profiles[0].screens[0].widgets.find((w) => w.id === "w-proxy-1")?.frame).toEqual({
      x: 0,
      y: 6,
      w: 6,
      h: 2,
    });

    doc = resizeWidget(doc, "profile-default", "screen-dashboard", "w-proxy-1", 12, 1);
    const resized = doc.profiles[0].screens[0].widgets.find((w) => w.id === "w-proxy-1")!;
    expect(resized.frame.w).toBe(8);
    expect(resized.frame.h).toBe(2);

    const dup = duplicateWidget(doc, "profile-default", "screen-dashboard", "w-proxy-1");
    doc = dup.document;
    expect(dup.duplicatedWidgetId).toBe("w-proxy-1-copy");
    const copy = doc.profiles[0].screens[0].widgets.find((w) => w.id === dup.duplicatedWidgetId)!;
    expect(copy.source).toEqual(proxyWidget.source);
    expect(validateLayoutDocument(doc)).toEqual([]);

    doc = updateWidget(doc, "profile-default", "screen-dashboard", "w-proxy-1", (w) => {
      w.locked = true;
    });
    expect(() => moveWidget(doc, "profile-default", "screen-dashboard", "w-proxy-1", 2, 0)).toThrowError(LayoutError);
    expect(() => resizeWidget(doc, "profile-default", "screen-dashboard", "w-proxy-1", 6, 2)).toThrowError(LayoutError);

    const beforeHide = doc.profiles[0].screens[0].widgets.find((w) => w.id === "w-dashboard-provider-claude")!.frame;
    doc = setWidgetHidden(doc, "profile-default", "screen-dashboard", "w-dashboard-provider-claude", true);
    const hidden = doc.profiles[0].screens[0].widgets.find((w) => w.id === "w-dashboard-provider-claude")!;
    expect(hidden.hidden).toBe(true);
    expect(hidden.frame).toEqual(beforeHide);

    doc = setWidgetHidden(doc, "profile-default", "screen-dashboard", "w-dashboard-provider-claude", false);
    const restored = doc.profiles[0].screens[0].widgets.find((w) => w.id === "w-dashboard-provider-claude")!;
    expect(restored.hidden).toBe(false);
    expect(restored.frame).toEqual(beforeHide);
    expect(validateLayoutDocument(doc)).toEqual([]);
  });

  it("handles grouping, cohesive group movement, partitioning, and ungrouping", () => {
    let doc = createDefaultLayoutDocument("macos");
    const g1 = groupWidgets(doc, "profile-default", "screen-system", ["w-system-cpu", "w-system-memory"], "Compute", {
      groupId: "g-compute",
      themeRef: { surfaceToken: "neutral" },
    });
    doc = g1.document;
    expect(g1.groupId).toBe("g-compute");

    doc = moveGroup(doc, "profile-default", "screen-system", "g-compute", 6, 0);
    const sys = doc.profiles[0].screens.find((s) => s.id === "screen-system")!;
    const frames = Object.fromEntries(sys.widgets.map((w) => [w.id, w.frame]));
    expect(frames["w-system-cpu"]).toEqual({ x: 4, y: 0, w: 4, h: 2 });
    expect(frames["w-system-memory"]).toEqual({ x: 8, y: 0, w: 4, h: 2 });
    expect(frames["w-system-disk"]).toEqual({ x: 8, y: 2, w: 4, h: 2 });

    doc = groupWidgets(doc, "profile-default", "screen-system", ["w-system-memory", "w-system-disk"], "Storage & RAM", {
      groupId: "g-storage",
    }).document;
    const afterPartition = doc.profiles[0].screens.find((s) => s.id === "screen-system")!;
    expect(afterPartition.groups.find((g) => g.id === "g-compute")?.widgetIds).toEqual(["w-system-cpu"]);
    expect(afterPartition.groups.find((g) => g.id === "g-storage")?.widgetIds).toEqual([
      "w-system-memory",
      "w-system-disk",
    ]);

    doc = removeWidgetsFromGroup(doc, "profile-default", "screen-system", "g-compute", ["w-system-cpu"]);
    expect(doc.profiles[0].screens.find((s) => s.id === "screen-system")?.groups.map((g) => g.id)).toEqual([
      "g-storage",
    ]);

    doc = updateGroup(doc, "profile-default", "screen-system", "g-storage", { name: "RAM + Disk", collapsed: true });
    const grp = doc.profiles[0].screens.find((s) => s.id === "screen-system")!.groups[0];
    expect(grp.name).toBe("RAM + Disk");
    expect(grp.collapsed).toBe(true);

    doc = ungroup(doc, "profile-default", "screen-system", "g-storage");
    expect(doc.profiles[0].screens.find((s) => s.id === "screen-system")?.groups).toEqual([]);
    expect(validateLayoutDocument(doc)).toEqual([]);
  });

  it("transfers widgets across profiles and blocks transferring onto Shelf", () => {
    let doc = decodeLayoutDocument(loadFixtureText("multi-profile-studio.json"));

    expect(() =>
      transferWidget(doc, {
        widgetId: "w-provider-claude",
        fromProfileId: "profile-studio",
        fromScreenId: "screen-command",
        toProfileId: "profile-studio",
        toScreenId: "screen-shelf",
      }),
    ).toThrowError(LayoutError);

    doc = transferWidget(doc, {
      widgetId: "w-acct-alpha",
      fromProfileId: "profile-studio",
      fromScreenId: "screen-command",
      toProfileId: "profile-focus",
      toScreenId: "screen-focus",
      targetPosition: { x: 0, y: 2 },
    });

    const src = doc.profiles.find((p) => p.id === "profile-studio")!.screens.find((s) => s.id === "screen-command")!;
    const dst = doc.profiles.find((p) => p.id === "profile-focus")!.screens.find((s) => s.id === "screen-focus")!;
    expect(src.widgets.some((w) => w.id === "w-acct-alpha")).toBe(false);
    expect(src.groups.find((g) => g.id === "group-accounts")?.widgetIds).toEqual(["w-acct-alpha-dup", "w-grp-core"]);
    expect(dst.widgets.find((w) => w.id === "w-acct-alpha")?.frame).toEqual({ x: 0, y: 2, w: 6, h: 2 });
    expect(validateLayoutDocument(doc)).toEqual([]);
  });

  it("manages custom screens, profiles, Shelf semantics, and Settings snapshot adapter", () => {
    let doc = createDefaultLayoutDocument("macos");
    doc = addScreen(
      doc,
      "profile-default",
      {
        id: "screen-ops",
        name: "Ops & Proxy",
        kind: "grid",
        icon: "network",
        themeRef: { themeId: "circuit", appearance: "dark" },
        grid: { columns: 12, packing: "vertical", rowUnit: "standard" },
        widgets: [],
        groups: [],
      },
      { activate: true },
    );
    expect(doc.profiles[0].activeScreenId).toBe("screen-ops");

    doc = reorderScreens(doc, "profile-default", ["screen-ops", "screen-shelf"]);
    expect(doc.profiles[0].screens.map((s) => s.id)).toEqual([
      "screen-ops",
      "screen-shelf",
      "screen-dashboard",
      "screen-usage",
      "screen-system",
    ]);

    doc = updateShelfSemantics(doc, "profile-default", "screen-shelf", (shelf) => {
      shelf.expanded = true;
      shelf.compactColumns = 3;
      shelf.expandedColumns = 2;
      shelf.retentionDays = -5;
    });
    const shelf = doc.profiles[0].screens.find((s) => s.id === "screen-shelf")!.shelf!;
    expect(shelf).toEqual({
      expanded: true,
      compactColumns: 3,
      expandedColumns: 3,
      retentionDays: 0,
      captureEnabled: true,
      showFooterActions: true,
    });

    const dup = duplicateProfile(doc, "profile-default", {
      newName: "Work",
      newProfileId: "profile-work",
      activate: true,
    });
    doc = dup.document;
    expect(doc.activeProfileId).toBe("profile-work");
    expect(doc.profiles.find((p) => p.id === "profile-work")?.screens.find((s) => s.id === "screen-shelf")?.shelf).toEqual(
      shelf,
    );
    expect(validateLayoutDocument(doc)).toEqual([]);

    doc = removeProfile(doc, "profile-work");
    expect(doc.activeProfileId).toBe("profile-default");
    expect(() => removeProfile(doc, "profile-default")).toThrowError(LayoutError);

    // Adapter from live Windows `Settings` object.
    const legacySettings: Settings = {
      widgetHidden: [],
      widgetWindows: {},
      panelHidden: ["antigravity"],
      cardSizes: { claude: "m", codex: "m" },
      cardColors: { claude: "sky" },
      cardWindows: { claude: "week" },
      hiddenCardWindows: { claude: ["3p-5h"] },
      providerOrder: ["claude", "codex", "cursor", "antigravity"],
      panelLayout: "custom",
      panelOrder: "manual",
      showsSpending: true,
      tab: "shelf",
      shelfExpanded: true,
      shelfRetentionDays: 14,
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
    const converted = convertLegacyLayout(
      snapshotFromLegacySettings(legacySettings, { theme: { selected: "frost" } }),
    );
    expect(converted.profiles[0].activeScreenId).toBe("screen-shelf");
    expect(converted.profiles[0].themeRef).toEqual({ themeId: "frost" });
    expect(converted.profiles[0].screens.find((s) => s.id === "screen-shelf")?.shelf?.expanded).toBe(true);
    expect(validateLayoutDocument(converted)).toEqual([]);
  });

  it("supports undo, redo, bounded history, reset, and undo after reset", () => {
    const initial = createDefaultLayoutDocument("macos");
    let history = createLayoutHistory(initial, { maxDepth: 3 });
    expect(canUndoLayout(history)).toBe(false);
    expect(canRedoLayout(history)).toBe(false);

    // No-op does not record an entry.
    history = applyLayoutChange(history, (d) => d);
    expect(canUndoLayout(history)).toBe(false);

    for (const label of ["Step 1", "Step 2", "Step 3", "Step 4"]) {
      history = applyLayoutChange(history, (d) => renameProfile(d, "profile-default", label));
    }
    expect(history.undoStack).toHaveLength(3);
    expect(history.current.profiles[0].name).toBe("Step 4");

    history = undoLayout(history);
    expect(history.current.profiles[0].name).toBe("Step 3");
    expect(canRedoLayout(history)).toBe(true);

    history = redoLayout(history);
    expect(history.current.profiles[0].name).toBe("Step 4");
    expect(canRedoLayout(history)).toBe(false);

    history = resetLayoutToBaseline(history);
    expect(history.current).toEqual(initial);
    expect(canUndoLayout(history)).toBe(true);

    history = undoLayout(history);
    expect(history.current.profiles[0].name).toBe("Step 4");

    history = applyLayoutChange(history, (d) =>
      setWidgetHidden(d, "profile-default", "screen-dashboard", "w-dashboard-provider-claude", true),
    );
    history = resetLayoutScreen(history, "profile-default", "screen-dashboard");
    const claude = history.current.profiles[0].screens[0].widgets.find((w) => w.id === "w-dashboard-provider-claude")!;
    expect(claude.hidden).toBe(false);
  });

  it("normalizes corrupt documents back to a valid canonical state", () => {
    const broken: LayoutDocument = {
      schemaVersion: 99,
      documentId: "   ",
      activeProfileId: "missing-profile",
      profiles: [
        {
          id: "p1",
          name: "Broken",
          activeScreenId: "missing-screen",
          screens: [
            {
              id: "s1",
              name: "Grid",
              kind: "grid",
              grid: { columns: 4, packing: "vertical", rowUnit: "standard" },
              widgets: [
                {
                  id: "dup",
                  kind: "providerTile",
                  source: { domain: "provider", targetId: "claude" },
                  frame: { x: -5, y: -2, w: 1, h: 0 },
                  hidden: false,
                  locked: false,
                },
                {
                  id: "dup",
                  kind: "providerTile",
                  source: { domain: "provider", targetId: "codex" },
                  frame: { x: 0, y: 0, w: 20, h: 2 },
                  hidden: false,
                  locked: false,
                },
              ],
              groups: [
                { id: "g1", name: "G", widgetIds: ["dup", "ghost", "dup"], collapsed: false },
                { id: "g2", name: "Empty", widgetIds: ["ghost"], collapsed: false },
              ],
            },
            {
              id: "s-shelf",
              name: "Shelf",
              kind: "shelf",
              grid: { columns: 12, packing: "none", rowUnit: "standard" },
              widgets: [
                {
                  id: "stray",
                  kind: "custom",
                  source: { domain: "tools", targetId: "x" },
                  frame: { x: 0, y: 0, w: 4, h: 2 },
                  hidden: false,
                  locked: false,
                },
              ],
              groups: [],
            },
          ],
        },
      ],
    };

    expect(validateLayoutDocument(broken).length).toBeGreaterThan(0);
    const repaired = normalizeLayoutDocument(broken);
    expect(validateLayoutDocument(repaired)).toEqual([]);
    expect(repaired.schemaVersion).toBe(LAYOUT_SCHEMA_VERSION);
    expect(repaired.activeProfileId).toBe("p1");
    expect(repaired.profiles[0].activeScreenId).toBe("s1");
    expect(repaired.profiles[0].screens[1].widgets).toEqual([]);
    expect(repaired.profiles[0].screens[1].shelf).toEqual(DEFAULT_SHELF_SEMANTICS);

    const emptyRepaired = normalizeLayoutDocument({
      schemaVersion: 1,
      documentId: "empty-doc",
      activeProfileId: "none",
      profiles: [],
    });
    expect(validateLayoutDocument(emptyRepaired)).toEqual([]);
    expect(emptyRepaired.documentId).toBe("empty-doc");
    expect(emptyRepaired.profiles).toHaveLength(1);
    expect(emptyRepaired.profiles[0].activeScreenId).toBe("screen-main");
  });

  it("duplicates screens with independent widget IDs and spans odd legacy dashboard tiles full width", () => {
    const legacy = convertLegacyLayout({
      platform: "macos",
      providerOrder: ["claude", "codex", "cursor"],
      connectedProviders: ["claude", "codex", "cursor"],
      panelHidden: [],
      dashboardHiddenStats: [],
      panelLayout: "grid",
      panelOrder: "manual",
      cardSizes: {},
      cardColors: {},
      cardWindows: {},
      hiddenCardWindows: {},
      showsSpending: true,
      shelfExpanded: false,
      shelfRetentionDays: 7,
      activeTab: "dashboard",
    });
    const dash = legacy.profiles[0].screens.find((s) => s.id === "screen-dashboard")!;
    expect(dash.widgets.find((w) => w.id === "w-dashboard-provider-cursor")?.frame).toEqual({
      x: 0,
      y: 2,
      w: 12,
      h: 2,
    });

    const dup = duplicateScreen(legacy, "profile-default", "screen-dashboard", {
      newName: "Dashboard Alt",
      activate: true,
    });
    const alt = dup.document.profiles[0].screens.find((s) => s.id === dup.screenId)!;
    expect(alt.builtInRole).toBeUndefined();
    expect(alt.name).toBe("Dashboard Alt");
    const origIds = new Set(dash.widgets.map((w) => w.id));
    expect(alt.widgets.every((w) => !origIds.has(w.id))).toBe(true);
    expect(validateLayoutDocument(dup.document)).toEqual([]);
  });
});

interface EquivalenceSuite {
  responsiveCases: Array<{
    name: string;
    fixture: string;
    profileId: string;
    screenId: string;
    columns: number;
    expectedTotalRows: number;
    expectedHiddenWidgetIds: string[];
    expectedPlacements: LayoutPlacement[];
  }>;
  legacyCases: Array<{
    name: string;
    snapshot: LegacyLayoutSnapshot;
    expectedActiveScreenId: string;
    expectedProfileThemeId: string | null;
    expectedShelfExpanded: boolean;
    expectedShelfRetentionDays: number;
    expectedDashboardVisibleOrder: string[] | null;
    expectedUsageVisibleFrames: LayoutPlacement[];
  }>;
  mutationScript: {
    fixture: string;
    profileId: string;
    steps: Array<{
      op: string;
      screenId?: string;
      fromScreenId?: string;
      toScreenId?: string;
      widgetId?: string;
      newWidgetId?: string;
      x?: number;
      y?: number;
      w?: number;
      h?: number;
      groupId?: string;
      name?: string;
      widgetIds?: string[];
    }>;
    expectedDashboardFrames: LayoutPlacement[];
    expectedSystemFrames: LayoutPlacement[];
    expectedDashboardGroupMembers: string[];
  };
}

describe("cross-platform equivalence scenarios", () => {
  it("matches every shared responsive, legacy, and mutation scenario identically to Swift", () => {
    const suite = JSON.parse(loadFixtureText("equivalence-scenarios.json")) as EquivalenceSuite;

    for (const scenario of suite.responsiveCases) {
      const doc = decodeLayoutDocument(loadFixtureText(scenario.fixture));
      const profile = doc.profiles.find((p) => p.id === scenario.profileId)!;
      const screen = profile.screens.find((s) => s.id === scenario.screenId)!;
      const result = resolveResponsiveLayout(screen, scenario.columns);
      expect(result.totalRows, scenario.name).toBe(scenario.expectedTotalRows);
      expect(result.hiddenWidgetIds, scenario.name).toEqual(scenario.expectedHiddenWidgetIds);
      expect(result.placements, scenario.name).toEqual(scenario.expectedPlacements);
    }

    for (const scenario of suite.legacyCases) {
      const doc = convertLegacyLayout(scenario.snapshot);
      expect(validateLayoutDocument(doc), scenario.name).toEqual([]);
      const profile = doc.profiles[0];
      expect(profile.activeScreenId, scenario.name).toBe(scenario.expectedActiveScreenId);
      expect(profile.themeRef?.themeId ?? null, scenario.name).toBe(scenario.expectedProfileThemeId);

      const shelf = profile.screens.find((s) => s.kind === "shelf")!.shelf!;
      expect(shelf.expanded, scenario.name).toBe(scenario.expectedShelfExpanded);
      expect(shelf.retentionDays, scenario.name).toBe(scenario.expectedShelfRetentionDays);

      if (scenario.expectedDashboardVisibleOrder !== null) {
        const dash = profile.screens.find((s) => s.id === "screen-dashboard")!;
        expect(visibleWidgetsInReadingOrder(dash).map((w) => w.id), scenario.name).toEqual(
          scenario.expectedDashboardVisibleOrder,
        );
      } else {
        expect(profile.screens.find((s) => s.id === "screen-dashboard")).toBeUndefined();
      }

      const usage = profile.screens.find((s) => s.id === "screen-usage")!;
      expect(
        visibleWidgetsInReadingOrder(usage).map((w) => ({ widgetId: w.id, frame: w.frame })),
        scenario.name,
      ).toEqual(scenario.expectedUsageVisibleFrames);
    }

    const script = suite.mutationScript;
    let doc = decodeLayoutDocument(loadFixtureText(script.fixture));
    for (const step of script.steps) {
      switch (step.op) {
        case "move":
          doc = moveWidget(doc, script.profileId, step.screenId!, step.widgetId!, step.x!, step.y!);
          break;
        case "resize":
          doc = resizeWidget(doc, script.profileId, step.screenId!, step.widgetId!, step.w!, step.h!);
          break;
        case "duplicate":
          doc = duplicateWidget(doc, script.profileId, step.screenId!, step.widgetId!, {
            newWidgetId: step.newWidgetId,
          }).document;
          break;
        case "hide":
          doc = setWidgetHidden(doc, script.profileId, step.screenId!, step.widgetId!, true);
          break;
        case "show":
          doc = setWidgetHidden(doc, script.profileId, step.screenId!, step.widgetId!, false);
          break;
        case "group":
          doc = groupWidgets(doc, script.profileId, step.screenId!, step.widgetIds!, step.name!, {
            groupId: step.groupId,
          }).document;
          break;
        case "transfer":
          doc = transferWidget(doc, {
            widgetId: step.widgetId!,
            fromProfileId: script.profileId,
            fromScreenId: step.fromScreenId!,
            toProfileId: script.profileId,
            toScreenId: step.toScreenId!,
          });
          break;
        default:
          throw new Error(`Unknown op: ${step.op}`);
      }
    }

    expect(validateLayoutDocument(doc)).toEqual([]);
    const profile = doc.profiles.find((p) => p.id === script.profileId)!;
    const dash = profile.screens.find((s) => s.id === "screen-dashboard")!;
    const sys = profile.screens.find((s) => s.id === "screen-system")!;

    expect(visibleWidgetsInReadingOrder(dash).map((w) => ({ widgetId: w.id, frame: w.frame }))).toEqual(
      script.expectedDashboardFrames,
    );
    expect(visibleWidgetsInReadingOrder(sys).map((w) => ({ widgetId: w.id, frame: w.frame }))).toEqual(
      script.expectedSystemFrames,
    );
    expect(dash.groups.find((g) => g.id === "group-codex-pair")?.widgetIds).toEqual(
      script.expectedDashboardGroupMembers,
    );
  });
});
