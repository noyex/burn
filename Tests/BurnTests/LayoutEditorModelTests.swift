import Foundation
import Testing
@testable import Burn

// MARK: - Model

@MainActor
struct LayoutEditorModelTests {
    private func model() -> LayoutEditorModel {
        LayoutEditorModel(document: LegacyLayoutConverter.defaultDocument(platform: .macos))
    }

    private func item(_ id: String, _ model: LayoutEditorModel) throws -> LayoutCatalogItem {
        try #require(model.catalog.items.first { $0.id == id })
    }

    @Test func addUndoRedoKeepsSelectionAndValidity() throws {
        let m = model()
        m.beginEditing()
        let before = m.screen.widgets.count
        m.add(try item("system-cpu", m))
        #expect(m.screen.widgets.count == before + 1)
        let added = try #require(m.selection.first)
        #expect(m.screen.widgets.contains { $0.id == added })
        #expect(m.canUndo)
        m.undo()
        #expect(m.screen.widgets.count == before)
        #expect(m.selection.isEmpty)
        #expect(m.canRedo)
        m.redo()
        #expect(m.screen.widgets.contains { $0.id == added })
        #expect(LayoutEngine.validate(m.document).isEmpty)
    }

    @Test func hideRestoreDuplicateRemove() throws {
        let m = model()
        m.beginEditing()
        let id = try #require(m.screen.widgets.first { !$0.hidden }?.id)
        m.select(id)
        m.setHidden(true)
        #expect(m.hiddenWidgets.contains { $0.id == id })
        #expect(m.selection.isEmpty)
        m.setHidden(false, [id])
        #expect(!m.hiddenWidgets.contains { $0.id == id })
        m.duplicate([id])
        let copy = try #require(m.selection.first)
        #expect(copy != id)
        #expect(m.screen.widgets.first { $0.id == copy }?.source == m.screen.widgets.first { $0.id == id }?.source)
        m.remove([copy])
        #expect(!m.screen.widgets.contains { $0.id == copy })
        #expect(LayoutEngine.validate(m.document).isEmpty)
    }

    @Test func dragPreviewsWithoutHistoryAndCommitsOneStep() throws {
        let m = model()
        m.beginEditing()
        m.showScreen("screen-system")
        let cpu = try #require(m.screen.widgets.first { $0.id == "w-system-cpu" })
        m.beginInteraction(.move, widgetId: cpu.id)
        m.updateInteraction(target: LayoutFrame(x: 8, y: 0, w: cpu.frame.w, h: cpu.frame.h), translation: CGSize(width: 200, height: 0))
        #expect(!m.canUndo, "a live drag doesn't touch the history")
        #expect(m.displayedScreen.widgets.first { $0.id == cpu.id }?.frame.x == 8)
        #expect(m.screen.widgets.first { $0.id == cpu.id }?.frame.x == 0)
        m.commitInteraction()
        #expect(m.screen.widgets.first { $0.id == cpu.id }?.frame.x == 8)
        #expect(m.interaction == nil)
        m.undo()
        #expect(m.screen.widgets.first { $0.id == cpu.id }?.frame == cpu.frame)
        #expect(!m.canUndo)

        m.beginInteraction(.resize, widgetId: cpu.id)
        m.updateInteraction(target: LayoutFrame(x: 0, y: 0, w: 12, h: 3), translation: .zero)
        m.cancelInteraction()
        #expect(m.screen.widgets.first { $0.id == cpu.id }?.frame == cpu.frame)
        #expect(!m.canUndo)
    }

    @Test func keyboardNudgeAndResizeClampToTheGrid() throws {
        let m = model()
        m.beginEditing()
        m.showScreen("screen-system")
        m.select("w-system-disk")
        m.nudge(dx: 5, dy: 0)
        #expect(m.selectedWidget?.frame.x == 8, "already at the right edge")
        m.resizeSelection(dw: -10, dh: 0)
        #expect(m.selectedWidget?.frame.w == LayoutWidgetKind.resourceMetric.defaultConstraints.minW)
        m.selectNext()
        #expect(m.selection.count == 1)
    }

    @Test func lockedWidgetRefusesDragWithANotice() throws {
        let m = model()
        m.beginEditing()
        m.showScreen("screen-system")
        m.update("w-system-cpu") { $0.locked = true }
        m.beginInteraction(.move, widgetId: "w-system-cpu")
        #expect(m.interaction == nil)
        #expect(m.notice?.text.contains("locked") == true)
    }

    @Test func transferKeepsIdAndGroupsWork() throws {
        let m = model()
        m.beginEditing()
        m.showScreen("screen-system")
        m.select("w-system-cpu")
        m.select("w-system-memory", extending: true)
        m.groupSelection()
        let group = try #require(m.group(of: "w-system-cpu"))
        #expect(Set(group.widgetIds) == ["w-system-cpu", "w-system-memory"])
        m.ungroup(group.id)
        #expect(m.group(of: "w-system-cpu") == nil)

        m.transfer(["w-system-disk"], toScreen: "screen-dashboard")
        #expect(!m.screen.widgets.contains { $0.id == "w-system-disk" })
        let dashboard = try #require(m.profile.screens.first { $0.id == "screen-dashboard" })
        #expect(dashboard.widgets.contains { $0.id == "w-system-disk" })
        #expect(m.transferTargets.allSatisfy { entry in entry.screens.allSatisfy { $0.kind == .grid } })
    }

    @Test func undoFollowsTheChangeToItsScreen() throws {
        let m = model()
        m.beginEditing()
        m.showScreen("screen-system")
        m.remove(["w-system-cpu"])
        m.showScreen("screen-usage")
        m.undo()
        #expect(m.currentScreenId == "screen-system")
        #expect(m.screen.widgets.contains { $0.id == "w-system-cpu" })
    }

    @Test func screensVisibilityDefaultAndShelfProtection() throws {
        let m = model()
        m.beginEditing()
        m.addScreen()
        let added = m.currentScreenId
        #expect(m.renaming == .screen(added))
        m.renameScreen(added, to: "Night shift")
        #expect(m.screen.name == "Night shift")
        m.setDefaultScreen(added)
        #expect(m.isDefault(m.screen))

        m.setScreenHidden("screen-system", true)
        #expect(m.switcherScreens.contains { $0.id == "screen-system" }, "hidden screens stay reachable while editing")
        m.undo()
        #expect(!m.isHidden(try #require(m.profile.screens.first { $0.id == "screen-system" })))

        for screen in m.profile.screens { m.setScreenHidden(screen.id, true) }
        #expect(m.profile.screens.contains { !m.isHidden($0) }, "one screen always stays visible")

        m.removeScreen("screen-shelf")
        #expect(m.profile.screens.contains { $0.id == "screen-shelf" })
        m.endEditing()
        #expect(!m.isHidden(m.screen))
        #expect(!m.switcherScreens.isEmpty)
    }

    @Test func profilesCreateSwitchDefaultAndRemove() throws {
        let m = model()
        m.beginEditing()
        m.addProfile(named: "Client work", template: .duplicate)
        let created = m.currentProfileId
        #expect(created != "profile-default")
        #expect(m.profile.name == "Client work")
        m.setDefaultProfile(created)
        #expect(m.defaultProfileId == created)
        m.moveProfile(created, by: -1)
        #expect(m.document.profiles.first?.id == created)
        m.setPanelWidth(LayoutPanelWidth.wide)
        #expect(m.panelWidth == LayoutPanelWidth.wide)
        m.showProfile("profile-default")
        #expect(m.panelWidth == LayoutPanelWidth.narrow)
        m.removeProfile(created)
        #expect(m.document.profiles.count == 1)
        #expect(m.preferences.defaultProfileId == nil)
        m.undo()
        #expect(m.document.profiles.count == 2)
    }

    @Test func resetsAreUndoable() throws {
        let m = model()
        m.beginEditing()
        m.showScreen("screen-system")
        m.remove(["w-system-cpu"])
        m.resetScreen()
        #expect(m.screen.widgets.contains { $0.id == "w-system-cpu" })
        m.renameScreen("screen-system", to: "Mac")
        m.resetEverything()
        #expect(m.document.profiles == LegacyLayoutConverter.defaultDocument(platform: .macos).profiles)
        m.undo()
        #expect(m.screen.name == "Mac")
        m.revertSession()
        #expect(m.document.profiles == LegacyLayoutConverter.defaultDocument(platform: .macos).profiles)
    }

    @Test func clickActionsRouteToTheModelOrTheHost() throws {
        let m = model()
        var events: [LayoutWidgetEvent] = []
        m.onEvent = { events.append($0) }
        m.update("w-dashboard-system") { $0.setClickAction(.openScreen("screen-system")) }
        m.update("w-dashboard-provider-claude") { $0.setClickAction(.refresh) }
        m.activate(try #require(m.screen.widgets.first { $0.id == "w-dashboard-system" }))
        #expect(m.currentScreenId == "screen-system")
        m.showScreen("screen-dashboard")
        m.activate(try #require(m.screen.widgets.first { $0.id == "w-dashboard-provider-claude" }))
        #expect(events.map(\.action) == [.refresh])
        m.beginEditing()
        m.activate(try #require(m.screen.widgets.first { $0.id == "w-dashboard-provider-claude" }))
        #expect(events.count == 1, "clicks select while editing")
    }

    @Test func modelSavesAtomicallyWithCurrentScreenAsActive() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("burn-layout-model-\(UUID().uuidString)")
        let store = LayoutPersistence(directory: dir)
        let m = LayoutEditorModel.load(from: store)
        #expect(FileManager.default.fileExists(atPath: store.documentURL.path), "the migrated layout is written right away")
        m.showScreen("screen-system")
        m.beginEditing()
        m.setPanelWidth(LayoutPanelWidth.medium)
        m.flush()
        let reloaded = store.load { Issue.record("should read the saved file"); return LayoutDocument(documentId: "", activeProfileId: "", profiles: []) }
        #expect(reloaded.document.profiles[0].activeScreenId == "screen-system")
        #expect(reloaded.preferences.panelWidth(for: "profile-default") == LayoutPanelWidth.medium)

        let again = LayoutEditorModel.load(from: store)
        #expect(again.currentScreenId == "screen-system")
        #expect(again.panelWidth == LayoutPanelWidth.medium)
    }
}

@MainActor
struct LayoutEditorModelPruneTests {
    @Test func undoingAScreenDeletionBringsBackItsPreferences() {
        let m = LayoutEditorModel(document: LegacyLayoutConverter.defaultDocument(platform: .macos))
        m.beginEditing()
        m.setDefaultScreen("screen-system")
        m.removeScreen("screen-system")
        #expect(m.preferences.defaultScreens["profile-default"] == nil)
        m.undo()
        #expect(m.preferences.defaultScreens["profile-default"] == "screen-system")
        m.redo()
        #expect(!m.profile.screens.contains { $0.id == "screen-system" })
    }

    @Test func sessionChangesStayFalseAfterNavigationBeforeEditing() {
        let m = LayoutEditorModel(document: LegacyLayoutConverter.defaultDocument(platform: .macos))
        m.showScreen("screen-system")
        m.beginEditing()
        #expect(!m.hasSessionChanges)
        m.renameScreen("screen-system", to: "Mac")
        #expect(m.hasSessionChanges)
    }

    @Test func updateManyCommitsOneUndoStep() {
        let m = LayoutEditorModel(document: LegacyLayoutConverter.defaultDocument(platform: .macos))
        m.beginEditing()
        m.showScreen("screen-system")
        m.updateMany(["w-system-cpu", "w-system-memory"]) { $0.setStyle(.coral) }
        #expect(m.screen.widgets.first { $0.id == "w-system-cpu" }?.style == .coral)
        #expect(m.screen.widgets.first { $0.id == "w-system-memory" }?.style == .coral)
        m.undo()
        #expect(m.screen.widgets.first { $0.id == "w-system-cpu" }?.style == .neutral)
        #expect(m.screen.widgets.first { $0.id == "w-system-memory" }?.style == .neutral)
        #expect(!m.canUndo)
    }
}
