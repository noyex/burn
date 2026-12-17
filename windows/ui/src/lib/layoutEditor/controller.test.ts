import { describe, expect, it } from "vitest";
import { validateLayoutDocument } from "../layoutEngine";
import { filterWidgetTemplates } from "./catalog";
import { createMemoryLayoutAdapter } from "./persistence";
import { createLayoutEditorController } from "./store.svelte";

describe("LayoutEditorController", () => {
  it("supports searchable library add, move, dual-axis resize, config edits, duplicate, hide, restore, remove, and undo/redo", () => {
    const adapter = createMemoryLayoutAdapter();
    const controller = createLayoutEditorController({ persistence: adapter });

    // Searchable categorized library.
    const proxyMatches = filterWidgetTemplates(controller.catalog.templates, "latency", "System & Proxy");
    expect(proxyMatches).toHaveLength(1);
    expect(proxyMatches[0].kind).toBe("proxyStatus");

    const addedId = controller.addWidgetFromTemplate(proxyMatches[0]);
    expect(addedId).toBeTruthy();
    expect(controller.canUndo).toBe(true);

    // Move & dual-axis resize.
    expect(controller.moveWidget(addedId!, 6, 4)).toBe(true);
    expect(controller.resizeWidget(addedId!, 4, 3)).toBe(true);
    const resized = controller.activeScreen.widgets.find((w) => w.id === addedId);
    expect(resized?.frame.w).toBe(4);
    expect(resized?.frame.h).toBe(3);

    // Edit title, icon, source, metric, display options, styling token, safe click action.
    expect(
      controller.updateWidgetConfig(addedId!, {
        title: "Router Health",
        icon: "network",
        source: { domain: "proxy", targetId: "local-router", scope: "requests" },
        display: { density: "compact", showSparkline: false, subtitle: "Local" },
        surfaceToken: "sky",
        clickAction: { type: "openKnownUrl", target: "claude-console" },
      }),
    ).toBe(true);

    const edited = controller.activeScreen.widgets.find((w) => w.id === addedId);
    expect(edited?.title).toBe("Router Health");
    expect(edited?.source.scope).toBe("requests");
    expect(edited?.themeRef?.surfaceToken).toBe("sky");
    expect(edited?.options?.icon).toBe("network");
    expect(edited?.options?.clickActionType).toBe("openKnownUrl");

    // Duplicate, hide, restore, remove.
    const dupId = controller.duplicateWidget(addedId!);
    expect(dupId).toBeTruthy();
    expect(controller.hideWidget(dupId!)).toBe(true);
    expect(controller.hiddenWidgets.some((w) => w.id === dupId)).toBe(true);
    expect(controller.restoreWidget(dupId!)).toBe(true);
    expect(controller.hiddenWidgets.some((w) => w.id === dupId)).toBe(false);
    expect(controller.removeWidget(dupId!)).toBe(true);
    expect(controller.activeScreen.widgets.some((w) => w.id === dupId)).toBe(false);

    // Undo / redo / reset.
    expect(controller.undo()).toBe(true);
    expect(controller.activeScreen.widgets.some((w) => w.id === dupId)).toBe(true);
    expect(controller.redo()).toBe(true);
    expect(controller.activeScreen.widgets.some((w) => w.id === dupId)).toBe(false);
    expect(controller.resetActiveScreen()).toBe(true);
    expect(controller.activeScreen.widgets.some((w) => w.id === addedId)).toBe(false);
    expect(validateLayoutDocument(controller.document)).toEqual([]);
  });

  it("supports grouping, ungrouping, group membership updates, and transferring widgets across screens and profiles", () => {
    const controller = createLayoutEditorController();
    const initialIds = controller.visibleWidgets.slice(0, 2).map((w) => w.id);
    expect(initialIds).toHaveLength(2);

    const groupId = controller.groupWidgets(initialIds, "Core AI");
    expect(groupId).toBeTruthy();
    expect(controller.activeScreen.groups).toHaveLength(1);
    expect(controller.renameGroup(groupId!, "Primary Providers")).toBe(true);
    expect(controller.toggleGroupCollapsed(groupId!)).toBe(true);
    expect(controller.activeScreen.groups[0].collapsed).toBe(true);

    expect(controller.removeWidgetFromGroup(groupId!, initialIds[0])).toBe(true);
    expect(controller.addWidgetToGroup(groupId!, initialIds[0])).toBe(true);
    expect(controller.ungroup(groupId!)).toBe(true);
    expect(controller.activeScreen.groups).toHaveLength(0);

    // Transfer widget to a newly created custom screen.
    const customScreenId = controller.addCustomScreen("Ops", { icon: "server", activate: false });
    expect(customScreenId).toBeTruthy();
    const widgetToMove = initialIds[0];
    expect(controller.transferWidget(widgetToMove, controller.activeProfile.id, customScreenId!)).toBe(true);

    const opsScreen = controller.screens.find((s) => s.id === customScreenId);
    expect(opsScreen?.widgets.some((w) => w.id === widgetToMove)).toBe(true);
    expect(validateLayoutDocument(controller.document)).toEqual([]);
  });

  it("supports custom screen and profile management, visibility, defaults, panel width, and preserves Shelf", () => {
    const adapter = createMemoryLayoutAdapter();
    const controller = createLayoutEditorController({ persistence: adapter });

    // Shelf exists and preserves ShelfSemantics.
    const shelfScreen = controller.screens.find((s) => s.kind === "shelf");
    expect(shelfScreen).toBeDefined();
    expect(
      controller.updateShelf(shelfScreen!.id, (s) => {
        s.expanded = true;
        s.retentionDays = 30;
      }),
    ).toBe(true);
    const updatedShelf = controller.screens.find((s) => s.kind === "shelf");
    expect(updatedShelf?.shelf?.expanded).toBe(true);
    expect(updatedShelf?.shelf?.retentionDays).toBe(30);
    expect(updatedShelf?.widgets).toEqual([]);

    // Custom screen creation, naming, ordering, visibility, default, switching.
    const customId = controller.addCustomScreen("Focus", { icon: "star", activate: true });
    expect(customId).toBeTruthy();
    expect(controller.activeScreen.id).toBe(customId);
    expect(controller.renameScreen(customId!, "Deep Focus")).toBe(true);
    expect(controller.moveScreenBy(customId!, -1)).toBe(true);
    expect(controller.setDefaultScreen(customId!)).toBe(true);
    expect(controller.defaultScreenId).toBe(customId);

    // Hide shelf screen; ensure active stays valid.
    expect(controller.setScreenVisible(shelfScreen!.id, false)).toBe(true);
    expect(controller.visibleScreens.some((s) => s.id === shelfScreen!.id)).toBe(false);

    // Profile creation, rename, default, switch.
    const workProfileId = controller.addProfile("Work", { cloneActive: true, activate: true });
    expect(workProfileId).toBeTruthy();
    expect(controller.activeProfile.name).toBe("Work");
    expect(controller.setDefaultProfile(workProfileId!)).toBe(true);
    expect(controller.defaultProfileId).toBe(workProfileId);

    // Panel width persists and updates viewport columns.
    controller.setPanelWidth(644);
    expect(controller.panelWidth).toBe(644);
    expect(controller.viewportColumns).toBe(12);
    controller.togglePanelWidth();
    expect(controller.panelWidth).toBe(304);
    expect(controller.viewportColumns).toBe(4);

    // Re-hydrating from persistence restores default profile, default screen, and panel width.
    const rehydrated = createLayoutEditorController({ persistence: adapter });
    expect(rehydrated.activeProfile.id).toBe(workProfileId);
    expect(rehydrated.panelWidth).toBe(304);
    expect(validateLayoutDocument(rehydrated.document)).toEqual([]);
  });
});
