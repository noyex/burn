import Foundation
import Observation

/// What a widget click asks the host to do. Screen switches are handled by the model itself.
struct LayoutWidgetEvent: Equatable, Sendable {
    let widget: LayoutWidget
    let action: LayoutClickAction
}

/// State of the layout editor and viewer for one `LayoutDocument`.
///
/// Every document edit goes through `LayoutHistory` (so it can be undone) and through
/// `LayoutEngine` (so frames stay clamped, packed and non-overlapping). Which screen is on
/// screen is navigation, not an edit: it is kept here and only written into the saved file.
@MainActor
@Observable
final class LayoutEditorModel {
    // MARK: State

    private(set) var history: LayoutHistory
    private(set) var preferences: LayoutEditorPreferences
    var catalog: LayoutWidgetCatalog

    private(set) var currentProfileId: String
    private var screenByProfile: [String: String] = [:]

    private(set) var isEditing = false
    /// Widgets picked on the current screen; the last one picked drives the inspector.
    private(set) var selection: [String] = []
    var sheet: Sheet?
    /// A screen or profile being renamed in place.
    var renaming: RenameTarget?
    /// A live drag or resize, previewed without touching the history until it ends.
    private(set) var interaction: Interaction?
    /// A widget that was just added or moved, briefly highlighted.
    private(set) var spotlight: String?
    private(set) var notice: Notice?

    /// The host carries out clicks the model can't (links, refresh, copy, details).
    @ObservationIgnored var onEvent: ((LayoutWidgetEvent) -> Void)?
    /// Called after every saved change, e.g. to resize the panel.
    @ObservationIgnored var onChange: ((LayoutDocument, LayoutEditorPreferences) -> Void)?

    private(set) var saveIssue: String?
    @ObservationIgnored private let persistence: LayoutPersistence?
    @ObservationIgnored private let canSave: Bool
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var detached = false
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var spotlightTask: Task<Void, Never>?

    @ObservationIgnored private var undoSteps: [Step] = []
    @ObservationIgnored private var redoSteps: [Step] = []
    /// Mirrors the step stacks so SwiftUI notices undo and redo becoming available.
    private(set) var undoDepth = 0
    private(set) var redoDepth = 0
    @ObservationIgnored private var sessionStart: (document: LayoutDocument, preferences: LayoutEditorPreferences)?
    @ObservationIgnored private let factory: LayoutDocument

    enum Sheet: Equatable, Sendable {
        case library
        case inspector
        case screen
        case profiles
    }

    enum RenameTarget: Equatable, Sendable {
        case screen(String)
        case profile(String)
    }

    struct Notice: Equatable, Sendable {
        let id: UUID
        let text: String
        var canUndo: Bool
    }

    struct Interaction: Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            case move
            case resize
            case moveGroup(String)
        }

        let kind: Kind
        let widgetId: String
        /// Frame when the gesture started.
        let origin: LayoutFrame
        /// Where the widget lands if the gesture ends now.
        var target: LayoutFrame
        /// The screen as it would look after the gesture.
        var preview: LayoutScreen
        /// Pointer offset since the start, in points, for the lifted tile.
        var translation: CGSize
    }

    private enum Step {
        case document
        case preferences(LayoutEditorPreferences)
        case both(LayoutEditorPreferences)
    }

    // MARK: Init

    init(
        document: LayoutDocument,
        preferences: LayoutEditorPreferences = LayoutEditorPreferences(),
        catalog: LayoutWidgetCatalog = .standard(),
        factory: LayoutDocument = LegacyLayoutConverter.defaultDocument(platform: .macos),
        persistence: LayoutPersistence? = nil,
        canSave: Bool = true
    ) {
        let history = LayoutHistory(document: document, baseline: factory)
        let doc = history.current
        let prefs = preferences.pruned(for: doc)
        self.history = history
        self.preferences = prefs
        self.catalog = catalog
        self.factory = LayoutEngine.normalize(factory)
        self.persistence = persistence
        self.canSave = canSave
        currentProfileId = prefs.defaultProfileId.flatMap { id in doc.profiles.first { $0.id == id }?.id }
            ?? doc.activeProfileId
        for profile in doc.profiles {
            screenByProfile[profile.id] = prefs.defaultScreens[profile.id] ?? profile.activeScreenId
        }
        if !canSave {
            saveIssue = "This layout was saved by a newer Burn. Changes here won't be saved."
        }
        ensureVisibleScreen()
    }

    /// Loads the saved layout (or converts the Burn 1.x settings) and saves every change back.
    static func load(
        from persistence: LayoutPersistence = .standard,
        catalog: LayoutWidgetCatalog = .standard(),
        legacy: () -> LayoutDocument = { LegacyLayoutConverter.defaultDocument(platform: .macos) }
    ) -> LayoutEditorModel {
        let loaded = persistence.load(legacy: legacy)
        let model = LayoutEditorModel(document: loaded.document, preferences: loaded.preferences, catalog: catalog,
                                      persistence: persistence, canSave: loaded.canSave)
        if loaded.origin == .migrated || loaded.origin == .recoveredFromLegacy || loaded.origin == .restoredFromBackup {
            model.scheduleSave(immediately: true)
        }
        return model
    }

    // MARK: Derived

    var document: LayoutDocument { history.current }

    var profile: LayoutProfile {
        document.profiles.first { $0.id == currentProfileId } ?? document.profiles[0]
    }

    var currentScreenId: String {
        let profile = profile
        if let id = screenByProfile[profile.id], profile.screens.contains(where: { $0.id == id }) { return id }
        return profile.screens.first { $0.id == profile.activeScreenId }?.id ?? profile.screens[0].id
    }

    var screen: LayoutScreen {
        let id = currentScreenId
        return profile.screens.first { $0.id == id } ?? profile.screens[0]
    }

    /// What the canvas draws: the live preview while dragging, else the screen itself.
    var displayedScreen: LayoutScreen { interaction?.preview ?? screen }

    /// Screens in the switcher. Hidden ones only show while editing, so they can be brought back.
    var switcherScreens: [LayoutScreen] {
        profile.screens.filter { isEditing || !isHidden($0) }
    }

    func isHidden(_ screen: LayoutScreen) -> Bool {
        preferences.isHidden(screenId: screen.id, profileId: profile.id)
    }

    func isDefault(_ screen: LayoutScreen) -> Bool {
        (preferences.defaultScreens[profile.id] ?? profile.screens.first?.id) == screen.id
    }

    var defaultProfileId: String { preferences.defaultProfileId ?? document.activeProfileId }

    var panelWidth: Double { preferences.panelWidth(for: profile.id) }

    var canUndo: Bool { undoDepth > 0 }
    var canRedo: Bool { redoDepth > 0 }

    var selectedWidget: LayoutWidget? {
        guard let id = selection.last else { return nil }
        return screen.widgets.first { $0.id == id }
    }

    var hiddenWidgets: [LayoutWidget] { LayoutEditorOps.hiddenWidgets(on: screen) }

    func group(of widgetId: String) -> LayoutWidgetGroup? {
        screen.groups.first { $0.widgetIds.contains(widgetId) }
    }

    /// The document as it should be saved: the shown profile and screens become the active ones.
    var documentForSaving: LayoutDocument {
        var doc = document
        doc.activeProfileId = currentProfileId
        for index in doc.profiles.indices {
            let profile = doc.profiles[index]
            if let id = screenByProfile[profile.id], profile.screens.contains(where: { $0.id == id }) {
                doc.profiles[index].activeScreenId = id
            }
        }
        return doc
    }

    // MARK: Navigation

    func showProfile(_ id: String) {
        guard document.profiles.contains(where: { $0.id == id }), id != currentProfileId else { return }
        cancelInteraction()
        currentProfileId = id
        selection = []
        ensureVisibleScreen()
        scheduleSave()
    }

    func showScreen(_ id: String) {
        guard profile.screens.contains(where: { $0.id == id }) else { return }
        guard id != currentScreenId else { return }
        cancelInteraction()
        screenByProfile[profile.id] = id
        selection = []
        if sheet == .inspector { sheet = nil }
        scheduleSave()
    }

    /// Moves to the next or previous screen in the switcher.
    func showAdjacentScreen(_ offset: Int) {
        let screens = switcherScreens
        guard let index = screens.firstIndex(where: { $0.id == currentScreenId }), !screens.isEmpty else { return }
        let next = (index + offset + screens.count) % screens.count
        showScreen(screens[next].id)
    }

    /// Runs a widget's click action outside edit mode.
    func activate(_ widget: LayoutWidget) {
        guard !isEditing else {
            select(widget.id)
            return
        }
        let action = widget.clickAction
        switch action {
        case .none:
            return
        case let .openScreen(id):
            showScreen(id)
        default:
            onEvent?(LayoutWidgetEvent(widget: widget, action: action))
        }
    }

    // MARK: Editing session

    func beginEditing() {
        guard !isEditing else { return }
        sessionStart = (document, preferences)
        isEditing = true
    }

    func endEditing() {
        cancelInteraction()
        isEditing = false
        selection = []
        sheet = nil
        renaming = nil
        sessionStart = nil
        ensureVisibleScreen()
        scheduleSave(immediately: true)
    }

    var hasSessionChanges: Bool {
        guard let start = sessionStart else { return false }
        return start.document.profiles != document.profiles || start.preferences != preferences
    }

    /// Puts everything back the way it was when editing started. Undoable.
    func revertSession() {
        guard let start = sessionStart else { return }
        applyReset(to: start.document, preferences: start.preferences, message: "Changes reverted")
    }

    /// Resets the current screen to Burn's default for its role (built-in screens) or empties it.
    func resetScreen() {
        let screen = screen
        let replacement: LayoutScreen
        if let builtIn = factoryScreen(for: screen) {
            replacement = builtIn
        } else {
            replacement = LayoutScreen(id: screen.id, name: screen.name, kind: screen.kind, builtInRole: screen.builtInRole,
                                       icon: screen.icon, themeRef: screen.themeRef, grid: screen.grid,
                                       shelf: screen.kind == .shelf ? screen.shelf : nil)
        }
        let profileId = profile.id
        apply("Screen reset") { [history] _ in
            try history.resettingScreen(profileId: profileId, screenId: screen.id, to: replacement).current
        }
        selection = []
    }

    var canResetScreenToDefault: Bool { factoryScreen(for: screen) != nil }

    /// Resets the whole layout, every profile included, to Burn's default. Undoable.
    func resetEverything() {
        applyReset(to: factory, preferences: LayoutEditorPreferences(), message: "Layout reset to default")
    }

    private func factoryScreen(for screen: LayoutScreen) -> LayoutScreen? {
        guard let role = screen.builtInRole else { return nil }
        return factory.profiles.first?.screens.first { $0.builtInRole == role }
    }

    private func applyReset(to target: LayoutDocument, preferences newPrefs: LayoutEditorPreferences, message: String) {
        cancelInteraction()
        let beforePrefs = preferences
        let next = history.resetting(to: target)
        let docChanged = next.current != history.current
        let prefs = newPrefs.pruned(for: next.current)
        let prefsChanged = prefs != beforePrefs
        guard docChanged || prefsChanged else { return }
        history = next
        preferences = prefs
        record(docChanged && prefsChanged ? .both(beforePrefs) : docChanged ? .document : .preferences(beforePrefs))
        if !document.profiles.contains(where: { $0.id == currentProfileId }) {
            currentProfileId = preferences.defaultProfileId ?? document.activeProfileId
        }
        for profile in document.profiles where screenByProfile[profile.id] == nil {
            screenByProfile[profile.id] = profile.activeScreenId
        }
        selection = []
        ensureVisibleScreen()
        show(message, canUndo: true)
        scheduleSave()
    }

    // MARK: Undo

    func undo() {
        cancelInteraction()
        guard let step = undoSteps.popLast() else { return }
        let before = document
        switch step {
        case .document:
            history.undo()
            redoSteps.append(.document)
        case let .preferences(prefs):
            redoSteps.append(.preferences(preferences))
            preferences = prefs
        case let .both(prefs):
            history.undo()
            redoSteps.append(.both(preferences))
            preferences = prefs
        }
        syncDepth()
        afterHistoryJump(from: before)
    }

    func redo() {
        cancelInteraction()
        guard let step = redoSteps.popLast() else { return }
        let before = document
        switch step {
        case .document:
            history.redo()
            undoSteps.append(.document)
        case let .preferences(prefs):
            undoSteps.append(.preferences(preferences))
            preferences = prefs
        case let .both(prefs):
            history.redo()
            undoSteps.append(.both(preferences))
            preferences = prefs
        }
        syncDepth()
        afterHistoryJump(from: before)
    }

    /// After undo or redo, follow the change to the screen it happened on so it doesn't go unseen.
    private func afterHistoryJump(from before: LayoutDocument) {
        if !document.profiles.contains(where: { $0.id == currentProfileId }) {
            currentProfileId = document.activeProfileId
        }
        if let changed = Self.firstChangedScreen(from: before, to: document) {
            if changed.profileId != currentProfileId, document.profiles.contains(where: { $0.id == changed.profileId }) {
                currentProfileId = changed.profileId
            }
            if profile.screens.contains(where: { $0.id == changed.screenId }) {
                screenByProfile[currentProfileId] = changed.screenId
            }
        }
        let ids = Set(screen.widgets.filter { !$0.hidden }.map(\.id))
        selection = selection.filter(ids.contains)
        ensureVisibleScreen()
        scheduleSave()
    }

    static func firstChangedScreen(from a: LayoutDocument, to b: LayoutDocument) -> (profileId: String, screenId: String)? {
        for profile in b.profiles {
            guard let old = a.profiles.first(where: { $0.id == profile.id }) else {
                return profile.screens.first.map { (profile.id, $0.id) }
            }
            for screen in profile.screens where old.screens.first(where: { $0.id == screen.id }) != screen {
                return (profile.id, screen.id)
            }
        }
        return nil
    }

    // MARK: Core edit plumbing

    /// Applies a document edit as one undo step. Returns false (and says why) when the engine refuses.
    @discardableResult
    private func apply(_ message: String? = nil, _ transform: (LayoutDocument) throws -> LayoutDocument) -> Bool {
        do {
            let next = try history.applying(transform)
            guard next.current != history.current else { return true }
            history = next
            // Preferences that pointed at something just removed are pruned in the same step, so
            // undo brings both back together.
            let before = preferences
            preferences = preferences.pruned(for: document)
            record(preferences == before ? .document : .both(before))
            if let message { show(message, canUndo: true) }
            scheduleSave()
            return true
        } catch {
            show(Self.describe(error), canUndo: false)
            return false
        }
    }

    private func updatePreferences(_ message: String? = nil, _ mutate: (inout LayoutEditorPreferences) -> Void) {
        var next = preferences
        mutate(&next)
        next = next.pruned(for: document)
        guard next != preferences else { return }
        let before = preferences
        preferences = next
        record(.preferences(before))
        if let message { show(message, canUndo: true) }
        scheduleSave()
    }

    private func record(_ step: Step) {
        undoSteps.append(step)
        if undoSteps.count > 200 { undoSteps.removeFirst(undoSteps.count - 200) }
        redoSteps = []
        syncDepth()
    }

    private func syncDepth() {
        undoDepth = undoSteps.count
        redoDepth = redoSteps.count
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case LayoutError.widgetLocked: "That widget is locked. Unlock it in its settings first."
        case LayoutError.emptyScreens: "A profile needs at least one screen."
        case LayoutError.emptyProfiles: "Burn needs at least one profile."
        case let LayoutError.invalidName(reason): reason
        case LayoutError.incompatibleScreenKind: "The Shelf holds screenshots, not widgets."
        default: (error as? LocalizedError)?.errorDescription ?? "That didn't work."
        }
    }

    // MARK: Selection

    func select(_ id: String?, extending: Bool = false) {
        guard let id else {
            selection = []
            if sheet == .inspector { sheet = nil }
            return
        }
        if extending {
            if selection.contains(id) { selection.removeAll { $0 == id } } else { selection.append(id) }
        } else {
            selection = [id]
        }
    }

    func isSelected(_ id: String) -> Bool { selection.contains(id) }

    /// Tab and Shift-Tab walk the widgets in reading order.
    func selectNext(_ forward: Bool = true) {
        let ordered = LayoutEngine.visibleWidgetsInReadingOrder(on: screen).map(\.id)
        guard !ordered.isEmpty else { return }
        guard let current = selection.last, let index = ordered.firstIndex(of: current) else {
            selection = [forward ? ordered[0] : ordered[ordered.count - 1]]
            return
        }
        selection = [ordered[(index + (forward ? 1 : -1) + ordered.count) % ordered.count]]
    }

    // MARK: Widgets

    func add(_ item: LayoutCatalogItem, at position: (x: Int, y: Int)? = nil) {
        guard screen.kind == .grid else {
            show("The Shelf holds screenshots. Pick another screen to add widgets.", canUndo: false)
            return
        }
        var newId: String?
        let profileId = profile.id
        let screenId = screen.id
        apply("Added \(item.title)") { doc in
            let result = try LayoutEditorOps.addItem(item, to: doc, profileId: profileId, screenId: screenId, at: position)
            newId = result.widgetId
            return result.document
        }
        if let newId {
            selection = [newId]
            flash(newId)
        }
    }

    func remove(_ ids: [String]? = nil) {
        let targets = ids ?? selection
        guard !targets.isEmpty else { return }
        let (profileId, screenId) = (profile.id, screen.id)
        apply(targets.count == 1 ? "Removed" : "Removed \(targets.count) widgets") { doc in
            try targets.reduce(doc) { try LayoutEngine.removeWidget(from: $0, profileId: profileId, screenId: screenId, widgetId: $1) }
        }
        selection.removeAll { targets.contains($0) }
        if selection.isEmpty, sheet == .inspector { sheet = nil }
    }

    func duplicate(_ ids: [String]? = nil) {
        let targets = ids ?? selection
        guard !targets.isEmpty else { return }
        let (profileId, screenId) = (profile.id, screen.id)
        var copies: [String] = []
        apply(targets.count == 1 ? "Duplicated" : "Duplicated \(targets.count) widgets") { doc in
            try targets.reduce(doc) { current, id in
                let result = try LayoutEngine.duplicateWidget(in: current, profileId: profileId, screenId: screenId, widgetId: id)
                copies.append(result.duplicatedWidgetId)
                return result.document
            }
        }
        if !copies.isEmpty {
            selection = copies
            copies.forEach(flash)
        }
    }

    func setHidden(_ hidden: Bool, _ ids: [String]? = nil) {
        let targets = ids ?? selection
        guard !targets.isEmpty else { return }
        let (profileId, screenId) = (profile.id, screen.id)
        let message = hidden ? (targets.count == 1 ? "Hidden. Bring it back from Hidden below." : "Hidden \(targets.count) widgets")
            : "Restored"
        apply(message) { doc in
            try targets.reduce(doc) {
                try LayoutEngine.setWidgetHidden(in: $0, profileId: profileId, screenId: screenId, widgetId: $1, hidden: hidden)
            }
        }
        if hidden {
            selection.removeAll { targets.contains($0) }
            if selection.isEmpty, sheet == .inspector { sheet = nil }
        } else {
            selection = targets
            targets.forEach(flash)
        }
    }

    func restoreAllHidden() {
        setHidden(false, hiddenWidgets.map(\.id))
    }

    /// Moves the selection by whole grid cells (arrow keys).
    func nudge(dx: Int, dy: Int) {
        guard let widget = selectedWidget else { return }
        if let group = group(of: widget.id), selection.count > 1, Set(selection).isSubset(of: Set(group.widgetIds)) {
            moveGroup(group.id, dx: dx, dy: dy)
            return
        }
        let (profileId, screenId) = (profile.id, screen.id)
        apply { doc in
            try LayoutEngine.moveWidget(in: doc, profileId: profileId, screenId: screenId, widgetId: widget.id,
                                        x: widget.frame.x + dx, y: max(0, widget.frame.y + dy))
        }
    }

    /// Grows or shrinks the selection by whole grid cells (Shift with arrow keys).
    func resizeSelection(dw: Int, dh: Int) {
        guard let widget = selectedWidget else { return }
        setSize(widget.id, w: widget.frame.w + dw, h: widget.frame.h + dh)
    }

    func setSize(_ id: String, w: Int, h: Int) {
        let (profileId, screenId) = (profile.id, screen.id)
        apply { doc in
            try LayoutEngine.resizeWidget(in: doc, profileId: profileId, screenId: screenId, widgetId: id,
                                          w: max(1, w), h: max(1, h))
        }
    }

    func moveGroup(_ groupId: String, dx: Int, dy: Int) {
        let (profileId, screenId) = (profile.id, screen.id)
        apply { doc in
            try LayoutEngine.moveGroup(in: doc, profileId: profileId, screenId: screenId, groupId: groupId,
                                       deltaX: dx, deltaY: dy)
        }
    }

    func setSpendPeriod(_ period: Period, widgetId: String) {
        guard !isEditing else { return }
        history.setSpendPeriod(period, widgetId: widgetId)
        scheduleSave()
    }

    /// Edits one widget's fields (title, icon, source, metric, display, style, click action, lock).
    func update(_ id: String, _ message: String? = nil, _ mutate: @escaping (inout LayoutWidget) -> Void) {
        updateMany([id], message, mutate)
    }

    /// Edits several widgets as a single undo step.
    func updateMany(_ ids: [String], _ message: String? = nil, _ mutate: @escaping (inout LayoutWidget) -> Void) {
        guard !ids.isEmpty else { return }
        let (profileId, screenId) = (profile.id, screen.id)
        apply(message) { doc in
            try ids.reduce(doc) { current, id in
                try LayoutEngine.updateWidget(in: current, profileId: profileId, screenId: screenId, widgetId: id, mutate: mutate)
            }
        }
    }

    /// Binds a widget to another source, keeping the metric only when the new source offers it.
    func setSource(_ id: String, _ option: LayoutSourceOption) {
        guard let current = screen.widgets.first(where: { $0.id == id }) else { return }
        let metrics = Set((current.kind == .spendSummary ? LayoutWidgetCatalog.spendMetrics : option.metrics).map(\.id))
        let followsBrand = current.themeRef?.surfaceToken == nil
            || current.style == catalog.sourceOption(current.source)?.style
        update(id) { widget in
            widget.source = option.source
            if let metric = widget.metric, !metrics.contains(metric) { widget.setOption(LayoutOptionKey.metric, nil) }
            if followsBrand { widget.setStyle(option.style) }
        }
    }

    /// Sends widgets to another screen, in this profile or another one. Their ids stay the same.
    func transfer(_ ids: [String]? = nil, toScreen screenId: String, inProfile profileId: String? = nil) {
        let targets = ids ?? selection
        guard !targets.isEmpty else { return }
        let from = (profile.id, screen.id)
        let toProfile = profileId ?? profile.id
        let name = document.profiles.first { $0.id == toProfile }?.screens.first { $0.id == screenId }?.name ?? "screen"
        apply("Moved to \(name)") { doc in
            try targets.reduce(doc) {
                try LayoutEngine.transferWidget(in: $0, widgetId: $1, fromProfileId: from.0, fromScreenId: from.1,
                                                toProfileId: toProfile, toScreenId: screenId)
            }
        }
        selection.removeAll { targets.contains($0) }
        if selection.isEmpty, sheet == .inspector { sheet = nil }
    }

    /// Screens widgets can be sent to: every other grid screen, grouped by profile.
    var transferTargets: [(profile: LayoutProfile, screens: [LayoutScreen])] {
        document.profiles.compactMap { profile in
            let screens = profile.screens.filter { $0.kind == .grid && !($0.id == screen.id && profile.id == self.profile.id) }
            return screens.isEmpty ? nil : (profile, screens)
        }
    }

    // MARK: Groups

    func groupSelection(named name: String? = nil) {
        guard !selection.isEmpty else { return }
        let (profileId, screenId) = (profile.id, screen.id)
        let title = name ?? LayoutEditorOps.uniqueName("Group", existing: screen.groups.map(\.name))
        let members = selection
        apply("Grouped") { doc in
            try LayoutEngine.groupWidgets(in: doc, profileId: profileId, screenId: screenId, widgetIds: members, name: title).document
        }
    }

    func ungroup(_ groupId: String? = nil) {
        let ids = groupId.map { [$0] } ?? Array(Set(selection.compactMap { group(of: $0)?.id }))
        guard !ids.isEmpty else { return }
        let (profileId, screenId) = (profile.id, screen.id)
        apply("Ungrouped") { doc in
            try ids.reduce(doc) { try LayoutEngine.ungroup(in: $0, profileId: profileId, screenId: screenId, groupId: $1) }
        }
    }

    func renameGroup(_ groupId: String, to name: String) {
        let (profileId, screenId) = (profile.id, screen.id)
        apply { doc in
            try LayoutEngine.updateGroup(in: doc, profileId: profileId, screenId: screenId, groupId: groupId, name: name)
        }
    }

    func selectGroup(_ groupId: String) {
        guard let group = screen.groups.first(where: { $0.id == groupId }) else { return }
        let visible = Set(screen.widgets.filter { !$0.hidden }.map(\.id))
        selection = group.widgetIds.filter(visible.contains)
    }

    // MARK: Drag and resize

    func beginInteraction(_ kind: Interaction.Kind, widgetId: String) {
        guard isEditing, screen.kind == .grid, let widget = screen.widgets.first(where: { $0.id == widgetId }) else { return }
        if widget.locked {
            show(Self.describe(LayoutError.widgetLocked(widgetId)), canUndo: false)
            return
        }
        if case .moveGroup = kind {} else if !isSelected(widgetId) { selection = [widgetId] }
        interaction = Interaction(kind: kind, widgetId: widgetId, origin: widget.frame, target: widget.frame,
                                  preview: screen, translation: .zero)
    }

    /// Updates the live preview. `target` is in canonical 12-column cells.
    func updateInteraction(target: LayoutFrame, translation: CGSize) {
        guard var current = interaction else { return }
        current.translation = translation
        let constraints = screen.widgets.first { $0.id == current.widgetId }.map { LayoutEngine.effectiveConstraints(for: $0) }
            ?? LayoutSizeConstraints(minW: 1, minH: 1)
        let clamped = LayoutEngine.clampFrame(target, constraints: constraints)
        if clamped != current.target {
            current.target = clamped
            current.preview = previewScreen(for: current) ?? screen
        }
        interaction = current
    }

    func commitInteraction() {
        guard let current = interaction else { return }
        interaction = nil
        guard current.target != current.origin else { return }
        let (profileId, screenId) = (profile.id, screen.id)
        let id = current.widgetId
        let target = current.target
        switch current.kind {
        case .move:
            apply { try LayoutEngine.moveWidget(in: $0, profileId: profileId, screenId: screenId, widgetId: id, x: target.x, y: target.y) }
        case .resize:
            apply {
                try LayoutEngine.resizeWidget(in: $0, profileId: profileId, screenId: screenId, widgetId: id,
                                              w: target.w, h: target.h, x: target.x, y: target.y)
            }
        case let .moveGroup(groupId):
            moveGroup(groupId, dx: target.x - current.origin.x, dy: target.y - current.origin.y)
        }
        flash(id)
    }

    func cancelInteraction() {
        interaction = nil
    }

    private func previewScreen(for interaction: Interaction) -> LayoutScreen? {
        let (profileId, screenId) = (profile.id, screen.id)
        let target = interaction.target
        let id = interaction.widgetId
        let doc: LayoutDocument?
        switch interaction.kind {
        case .move:
            doc = try? LayoutEngine.moveWidget(in: document, profileId: profileId, screenId: screenId, widgetId: id,
                                               x: target.x, y: target.y)
        case .resize:
            doc = try? LayoutEngine.resizeWidget(in: document, profileId: profileId, screenId: screenId, widgetId: id,
                                                 w: target.w, h: target.h, x: target.x, y: target.y)
        case let .moveGroup(groupId):
            doc = try? LayoutEngine.moveGroup(in: document, profileId: profileId, screenId: screenId, groupId: groupId,
                                              deltaX: target.x - interaction.origin.x, deltaY: target.y - interaction.origin.y)
        }
        return doc?.profiles.first { $0.id == profileId }?.screens.first { $0.id == screenId }
    }

    // MARK: Screens

    func addScreen(named name: String? = nil) {
        let newScreen = LayoutEditorOps.makeScreen(named: name, in: profile)
        let profileId = profile.id
        if apply("Screen added", { try LayoutEngine.addScreen(to: $0, profileId: profileId, screen: newScreen) }) {
            screenByProfile[profileId] = newScreen.id
            selection = []
            renaming = .screen(newScreen.id)
            scheduleSave()
        }
    }

    func renameScreen(_ id: String, to name: String) {
        let profileId = profile.id
        renaming = nil
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        apply { try LayoutEngine.renameScreen(in: $0, profileId: profileId, screenId: id, name: trimmed) }
    }

    func duplicateScreen(_ id: String) {
        let profileId = profile.id
        var newId: String?
        apply("Screen duplicated") { doc in
            let result = try LayoutEngine.duplicateScreen(in: doc, profileId: profileId, screenId: id)
            newId = result.screenId
            return result.document
        }
        if let newId { showScreen(newId) }
    }

    /// Deletes a screen. The Shelf is never deleted, only hidden, so screenshots always have a home.
    func removeScreen(_ id: String) {
        guard let target = profile.screens.first(where: { $0.id == id }) else { return }
        guard target.kind != .shelf else {
            show("The Shelf can be hidden but not deleted.", canUndo: false)
            return
        }
        let profileId = profile.id
        let wasCurrent = id == currentScreenId
        let index = profile.screens.firstIndex { $0.id == id } ?? 0
        if apply("Deleted \(target.name)", { try LayoutEngine.removeScreen(from: $0, profileId: profileId, screenId: id) }), wasCurrent {
            let screens = profile.screens
            screenByProfile[profileId] = screens[min(index, screens.count - 1)].id
            selection = []
            ensureVisibleScreen()
        }
    }

    func canRemoveScreen(_ screen: LayoutScreen) -> Bool {
        screen.kind != .shelf && profile.screens.count > 1
    }

    func moveScreen(_ id: String, by offset: Int) {
        let profileId = profile.id
        apply { try LayoutEditorOps.moveScreen(in: $0, profileId: profileId, screenId: id, by: offset) }
    }

    func setScreenIcon(_ id: String, _ icon: String?) {
        let profileId = profile.id
        apply { try LayoutEditorOps.setScreenIcon(in: $0, profileId: profileId, screenId: id, icon: icon) }
    }

    func setPacking(_ packing: LayoutPackingMode) {
        let (profileId, screenId) = (profile.id, screen.id)
        apply { try LayoutEngine.updateScreenGrid(in: $0, profileId: profileId, screenId: screenId, packing: packing) }
    }

    func setRowUnit(_ rowUnit: LayoutRowUnit) {
        let (profileId, screenId) = (profile.id, screen.id)
        apply { try LayoutEngine.updateScreenGrid(in: $0, profileId: profileId, screenId: screenId, rowUnit: rowUnit) }
    }

    /// Changes the Shelf screen `screenId` of the current profile, the shown screen by default.
    func updateShelf(on screenId: String? = nil, _ mutate: @escaping (inout ShelfSemantics) -> Void) {
        let (profileId, screenId) = (profile.id, screenId ?? screen.id)
        apply { try LayoutEngine.updateShelfSemantics(in: $0, profileId: profileId, screenId: screenId, mutate: mutate) }
    }

    /// Hides a screen from the switcher. The last visible screen can't be hidden.
    func setScreenHidden(_ id: String, _ hidden: Bool) {
        let profileId = profile.id
        if hidden {
            let visible = profile.screens.filter { !preferences.isHidden(screenId: $0.id, profileId: profileId) }
            guard visible.count > 1 || !visible.contains(where: { $0.id == id }) else {
                show("Keep at least one screen visible.", canUndo: false)
                return
            }
        }
        updatePreferences(hidden ? "Screen hidden from the switcher" : "Screen shown") {
            $0.setHidden(hidden, screenId: id, profileId: profileId)
            if hidden, $0.defaultScreens[profileId] == id { $0.defaultScreens[profileId] = nil }
        }
    }

    /// The screen this profile opens on.
    func setDefaultScreen(_ id: String) {
        let profileId = profile.id
        updatePreferences("Opens on this screen") {
            $0.defaultScreens[profileId] = id
            $0.setHidden(false, screenId: id, profileId: profileId)
        }
    }

    // MARK: Profiles

    func addProfile(named name: String? = nil, template: LayoutEditorOps.ProfileTemplate) {
        let base = profile.id
        var newId: String?
        let factory = factory
        apply("Profile added") { doc in
            let result = try LayoutEditorOps.addProfile(to: doc, name: name, template: template, basedOn: base, standard: factory)
            newId = result.profileId
            return result.document
        }
        if let newId {
            showProfile(newId)
            renaming = .profile(newId)
        }
    }

    func renameProfile(_ id: String, to name: String) {
        renaming = nil
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        apply { try LayoutEngine.renameProfile(in: $0, profileId: id, name: trimmed) }
    }

    func removeProfile(_ id: String) {
        guard let target = document.profiles.first(where: { $0.id == id }) else { return }
        if apply("Deleted \(target.name)", { try LayoutEngine.removeProfile(from: $0, profileId: id) }), id == currentProfileId {
            currentProfileId = document.profiles.first { $0.id == defaultProfileId }?.id ?? document.profiles[0].id
            selection = []
            ensureVisibleScreen()
        }
    }

    func moveProfile(_ id: String, by offset: Int) {
        apply { try LayoutEditorOps.moveProfile(in: $0, profileId: id, by: offset) }
    }

    func setDefaultProfile(_ id: String) {
        updatePreferences("Burn opens with this profile") { $0.defaultProfileId = id }
    }

    /// Sets or clears a profile's own theme override. Nil follows the app's selected theme.
    func setProfileTheme(_ themeId: String?, for profileId: String) {
        let trimmed = themeId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let ref = trimmed.flatMap { $0.isEmpty ? nil : LayoutThemeReference(themeId: $0) }
        apply { try LayoutEngine.updateProfileTheme(in: $0, profileId: profileId, themeRef: ref) }
    }

    func setPanelWidth(_ width: Double) {
        let profileId = profile.id
        updatePreferences { $0.setPanelWidth(width, for: profileId) }
    }

    // MARK: Notices

    func show(_ text: String, canUndo: Bool) {
        let notice = Notice(id: UUID(), text: text, canUndo: canUndo)
        self.notice = notice
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(canUndo ? 4 : 3))
            guard !Task.isCancelled else { return }
            if self?.notice?.id == notice.id { self?.notice = nil }
        }
    }

    func dismissNotice() {
        notice = nil
    }

    private func flash(_ id: String) {
        spotlight = id
        spotlightTask?.cancel()
        spotlightTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            if self?.spotlight == id { self?.spotlight = nil }
        }
    }

    // MARK: Saving

    /// Writes pending changes now, e.g. when the panel closes.
    func flush() {
        saveTask?.cancel()
        saveTask = nil
        save()
    }

    /// Stops all writes, pending ones included, e.g. before the host replaces the saved file.
    func detachFromDisk() {
        saveTask?.cancel()
        saveTask = nil
        detached = true
    }

    private func scheduleSave(immediately: Bool = false) {
        onChange?(document, preferences)
        guard persistence != nil, canSave, !detached else { return }
        saveTask?.cancel()
        if immediately {
            save()
            return
        }
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    private func save() {
        guard let persistence, canSave, !detached else { return }
        do {
            try persistence.save(documentForSaving, preferences: preferences)
            saveIssue = nil
        } catch {
            saveIssue = "Couldn't save the layout: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
        }
    }

    /// Keeps the shown screen in the switcher: a hidden screen is only shown while editing.
    private func ensureVisibleScreen() {
        let profile = profile
        if !profile.screens.contains(where: { $0.id == screenByProfile[profile.id] }) {
            screenByProfile[profile.id] = preferences.defaultScreens[profile.id] ?? profile.activeScreenId
        }
        guard !isEditing, isHidden(screen) else { return }
        if let visible = profile.screens.first(where: { !isHidden($0) }) {
            screenByProfile[profile.id] = visible.id
        }
    }
}
