import Foundation

/// Immutable undo/redo/reset history controller over a `LayoutDocument`.
struct LayoutHistory: Equatable, Sendable {
    private(set) var current: LayoutDocument
    let baseline: LayoutDocument
    private(set) var undoStack: [LayoutDocument]
    private(set) var redoStack: [LayoutDocument]
    let maxDepth: Int

    init(
        document: LayoutDocument,
        baseline: LayoutDocument? = nil,
        maxDepth: Int = 100
    ) {
        let normalizedCurrent = LayoutEngine.normalize(document)
        let normalizedBaseline = baseline.map(LayoutEngine.normalize) ?? normalizedCurrent
        self.current = normalizedCurrent
        self.baseline = normalizedBaseline
        self.undoStack = []
        self.redoStack = []
        self.maxDepth = max(1, maxDepth)
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    /// Keep a live widget choice across layout undo and redo without adding an edit or repacking cells.
    mutating func setSpendPeriod(_ period: Period, widgetId: String) {
        func update(_ document: inout LayoutDocument) {
            for p in document.profiles.indices {
                for s in document.profiles[p].screens.indices {
                    guard let w = document.profiles[p].screens[s].widgets.firstIndex(where: {
                        $0.id == widgetId && $0.kind == .spendSummary
                    }) else { continue }
                    document.profiles[p].screens[s].widgets[w].setOption(LayoutOptionKey.metric, .string(period.rawValue))
                    return
                }
            }
        }
        update(&current)
        for i in undoStack.indices { update(&undoStack[i]) }
        for i in redoStack.indices { update(&redoStack[i]) }
    }

    /// Returns a new history after applying `transform`. No-op edits do not add an undo step.
    func applying(_ transform: (LayoutDocument) throws -> LayoutDocument) throws -> LayoutHistory {
        let nextDoc = try transform(current)
        if nextDoc == current { return self }
        var copy = self
        copy.pushUndo(current)
        copy.current = nextDoc
        copy.redoStack = []
        return copy
    }

    mutating func perform(_ transform: (LayoutDocument) throws -> LayoutDocument) throws {
        self = try applying(transform)
    }

    func undoing() -> LayoutHistory {
        guard let previous = undoStack.last else { return self }
        var copy = self
        copy.undoStack.removeLast()
        copy.redoStack.append(current)
        copy.current = previous
        return copy
    }

    @discardableResult
    mutating func undo() -> Bool {
        guard canUndo else { return false }
        self = undoing()
        return true
    }

    func redoing() -> LayoutHistory {
        guard let restored = redoStack.last else { return self }
        var copy = self
        copy.redoStack.removeLast()
        copy.pushUndo(current)
        copy.current = restored
        return copy
    }

    @discardableResult
    mutating func redo() -> Bool {
        guard canRedo else { return false }
        self = redoing()
        return true
    }

    /// Resets the whole document to `baseline` (recording the prior state so the reset can be undone).
    func resettingToBaseline() -> LayoutHistory {
        resetting(to: baseline)
    }

    @discardableResult
    mutating func resetToBaseline() -> Bool {
        let next = resettingToBaseline()
        let changed = next.current != current
        self = next
        return changed
    }

    /// Resets the document to an explicit target layout (e.g. factory default), preserving undo.
    func resetting(to target: LayoutDocument) -> LayoutHistory {
        let normalized = LayoutEngine.normalize(target)
        if normalized == current { return self }
        var copy = self
        copy.pushUndo(current)
        copy.current = normalized
        copy.redoStack = []
        return copy
    }

    @discardableResult
    mutating func reset(to target: LayoutDocument) -> Bool {
        let next = resetting(to: target)
        let changed = next.current != current
        self = next
        return changed
    }

    /// Resets a single screen to a replacement screen (or its baseline counterpart when `replacement` is nil).
    func resettingScreen(
        profileId: String,
        screenId: String,
        to replacement: LayoutScreen? = nil
    ) throws -> LayoutHistory {
        let targetScreen: LayoutScreen
        if let replacement {
            targetScreen = LayoutEngine.packScreen(replacement)
        } else if let baseProfile = baseline.profiles.first(where: { $0.id == profileId }),
                  let baseScreen = baseProfile.screens.first(where: { $0.id == screenId }) {
            targetScreen = baseScreen
        } else {
            throw LayoutError.screenNotFound(screenId)
        }

        return try applying { doc in
            guard let pIdx = doc.profiles.firstIndex(where: { $0.id == profileId }) else {
                throw LayoutError.profileNotFound(profileId)
            }
            guard let sIdx = doc.profiles[pIdx].screens.firstIndex(where: { $0.id == screenId }) else {
                throw LayoutError.screenNotFound(screenId)
            }
            var next = doc
            var updated = targetScreen
            updated.id = screenId
            next.profiles[pIdx].screens[sIdx] = LayoutEngine.packScreen(updated)
            return LayoutEngine.normalize(next)
        }
    }

    mutating func resetScreen(
        profileId: String,
        screenId: String,
        to replacement: LayoutScreen? = nil
    ) throws {
        self = try resettingScreen(profileId: profileId, screenId: screenId, to: replacement)
    }

    private mutating func pushUndo(_ snapshot: LayoutDocument) {
        undoStack.append(snapshot)
        if undoStack.count > maxDepth {
            undoStack.removeFirst(undoStack.count - maxDepth)
        }
    }
}
