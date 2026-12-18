import Foundation

/// Pure, deterministic 12-column layout engine shared in behavior with `windows/ui/src/lib/layoutEngine/engine.ts`.
enum LayoutEngine {
    // MARK: - Comparison & ID Helpers

    /// UTF-16 code-unit order matches JavaScript `<` / `>` comparisons identically across platforms.
    static func compareIds(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf16.lexicographicallyPrecedes(rhs.utf16)
    }

    static func readingOrderLess(_ lhs: LayoutWidget, _ rhs: LayoutWidget) -> Bool {
        if lhs.frame.y != rhs.frame.y { return lhs.frame.y < rhs.frame.y }
        if lhs.frame.x != rhs.frame.x { return lhs.frame.x < rhs.frame.x }
        return compareIds(lhs.id, rhs.id)
    }

    static func nextStableId(base: String, existingIds: Set<String>) -> String {
        if !existingIds.contains(base) { return base }
        var suffix = 2
        while existingIds.contains("\(base)-\(suffix)") {
            suffix += 1
        }
        return "\(base)-\(suffix)"
    }

    static func allWidgetIds(in document: LayoutDocument) -> Set<String> {
        var ids = Set<String>()
        for profile in document.profiles {
            for screen in profile.screens {
                for widget in screen.widgets {
                    ids.insert(widget.id)
                }
            }
        }
        return ids
    }

    static func allGroupIds(in screen: LayoutScreen) -> Set<String> {
        Set(screen.groups.map(\.id))
    }

    static func allScreenIds(in profile: LayoutProfile) -> Set<String> {
        Set(profile.screens.map(\.id))
    }

    static func allProfileIds(in document: LayoutDocument) -> Set<String> {
        Set(document.profiles.map(\.id))
    }

    // MARK: - Constraints & Clamping

    static func effectiveConstraints(
        for widget: LayoutWidget,
        columns: Int = LayoutSchema.gridColumns
    ) -> LayoutSizeConstraints {
        let gridCols = max(1, min(columns, LayoutSchema.gridColumns))
        let base = widget.constraints ?? widget.kind.defaultConstraints
        let minW = clamp(base.minW, low: 1, high: gridCols)
        let minH = max(1, base.minH)
        let maxW = base.maxW.map { clamp($0, low: minW, high: gridCols) }
        let maxH = base.maxH.map { max(minH, $0) }
        return LayoutSizeConstraints(minW: minW, minH: minH, maxW: maxW, maxH: maxH)
    }

    static func clampFrame(
        _ frame: LayoutFrame,
        constraints: LayoutSizeConstraints,
        columns: Int = LayoutSchema.gridColumns
    ) -> LayoutFrame {
        let gridCols = max(1, min(columns, LayoutSchema.gridColumns))
        let minW = clamp(constraints.minW, low: 1, high: gridCols)
        let maxW = clamp(constraints.maxW ?? gridCols, low: minW, high: gridCols)
        let w = clamp(frame.w, low: minW, high: maxW)

        let minH = max(1, constraints.minH)
        let h: Int
        if let rawMaxH = constraints.maxH {
            h = clamp(frame.h, low: minH, high: max(minH, rawMaxH))
        } else {
            h = max(minH, frame.h)
        }

        let x = clamp(frame.x, low: 0, high: gridCols - w)
        let y = max(0, frame.y)
        return LayoutFrame(x: x, y: y, w: w, h: h)
    }

    static func normalizeShelf(_ shelf: ShelfSemantics?) -> ShelfSemantics {
        let base = shelf ?? .standard
        let compact = max(1, base.compactColumns)
        let expanded = max(compact, base.expandedColumns)
        let retention = max(0, base.retentionDays)
        return ShelfSemantics(
            expanded: base.expanded,
            compactColumns: compact,
            expandedColumns: expanded,
            retentionDays: retention,
            captureEnabled: base.captureEnabled,
            showFooterActions: base.showFooterActions
        )
    }

    // MARK: - Canonical 12-Column Packing & Non-Overlap

    /// Returns visible widgets on a screen sorted in canonical reading order `(y, x, id)`.
    static func visibleWidgetsInReadingOrder(on screen: LayoutScreen) -> [LayoutWidget] {
        screen.widgets.filter { !$0.hidden }.sorted(by: readingOrderLess)
    }

    /// Finds the top-most, left-most non-overlapping `(x, y)` slot on a 12-column grid.
    static func findFirstOpenSlot(
        occupied: [LayoutFrame],
        width: Int,
        height: Int,
        columns: Int = LayoutSchema.gridColumns
    ) -> LayoutFrame {
        let cols = max(1, columns)
        let w = clamp(width, low: 1, high: cols)
        let h = max(1, height)
        var y = 0
        while true {
            for x in 0...(cols - w) {
                let candidate = LayoutFrame(x: x, y: y, w: w, h: h)
                if !occupied.contains(where: { $0.intersects(candidate) }) {
                    return candidate
                }
            }
            y += 1
        }
    }

    /// Deterministically clamps frames, resolves all overlaps, and compacts vertically when configured.
    /// `pinnedWidgetIds` claim their target coordinates before other visible widgets are pushed down.
    static func packScreen(_ screen: LayoutScreen, pinnedWidgetIds: [String] = []) -> LayoutScreen {
        var next = screen
        if next.kind == .shelf {
            next.widgets = []
            next.groups = []
            next.shelf = normalizeShelf(next.shelf)
            return next
        }

        next.grid.columns = LayoutSchema.gridColumns

        // Clamp every widget (including hidden ones so remembered positions stay valid).
        var clampedById: [String: LayoutWidget] = [:]
        clampedById.reserveCapacity(next.widgets.count)
        for var widget in next.widgets {
            let constraints = effectiveConstraints(for: widget, columns: LayoutSchema.gridColumns)
            widget.frame = clampFrame(widget.frame, constraints: constraints, columns: LayoutSchema.gridColumns)
            clampedById[widget.id] = widget
        }

        let visible = next.widgets.compactMap { widget -> LayoutWidget? in
            guard let clamped = clampedById[widget.id], !clamped.hidden else { return nil }
            return clamped
        }

        // Order: pinned widgets first (in caller order), then remaining visible widgets in reading order.
        var pinnedOrdered: [LayoutWidget] = []
        var seenPinned = Set<String>()
        for id in pinnedWidgetIds where !seenPinned.contains(id) {
            if let widget = clampedById[id], !widget.hidden {
                pinnedOrdered.append(widget)
                seenPinned.insert(id)
            }
        }
        let unpinnedOrdered = visible
            .filter { !seenPinned.contains($0.id) }
            .sorted(by: readingOrderLess)

        // Phase 1: deterministic push-down to eliminate every overlap.
        var placed: [LayoutWidget] = []
        placed.reserveCapacity(visible.count)

        for var widget in pinnedOrdered + unpinnedOrdered {
            while true {
                var pushY = widget.frame.y
                var collided = false
                for existing in placed where existing.frame.intersects(widget.frame) {
                    collided = true
                    if existing.frame.bottom > pushY {
                        pushY = existing.frame.bottom
                    }
                }
                if !collided { break }
                widget.frame.y = pushY
            }
            placed.append(widget)
        }

        // Phase 2: deterministic vertical compaction when enabled.
        let finalPlaced: [LayoutWidget]
        if next.grid.packing == .vertical {
            let sorted = placed.sorted(by: readingOrderLess)
            var compacted: [LayoutWidget] = []
            compacted.reserveCapacity(sorted.count)
            for var widget in sorted {
                var candidateY = 0
                while true {
                    let probe = LayoutFrame(x: widget.frame.x, y: candidateY, w: widget.frame.w, h: widget.frame.h)
                    var nextY = candidateY
                    var collided = false
                    for existing in compacted where existing.frame.intersects(probe) {
                        collided = true
                        if existing.frame.bottom > nextY {
                            nextY = existing.frame.bottom
                        }
                    }
                    if !collided { break }
                    candidateY = nextY
                }
                widget.frame.y = candidateY
                compacted.append(widget)
            }
            finalPlaced = compacted
        } else {
            finalPlaced = placed
        }

        for widget in finalPlaced {
            clampedById[widget.id] = widget
        }

        next.widgets = next.widgets.compactMap { clampedById[$0.id] }
        return next
    }

    // MARK: - Responsive Packing

    static func resolveResponsiveLayout(
        screen: LayoutScreen,
        preset: LayoutViewportPreset
    ) -> LayoutResponsiveResult {
        resolveResponsiveLayout(screen: screen, columns: preset.rawValue)
    }

    /// Projects a canonical 12-column grid screen onto `columns` (1...12) without mutating the document.
    static func resolveResponsiveLayout(
        screen: LayoutScreen,
        columns: Int
    ) -> LayoutResponsiveResult {
        let targetColumns = clamp(columns, low: 1, high: LayoutSchema.gridColumns)
        if screen.kind == .shelf {
            return LayoutResponsiveResult(columns: targetColumns, totalRows: 0, placements: [], hiddenWidgetIds: [])
        }

        let packed = packScreen(screen)
        let hiddenIds = packed.widgets.filter(\.hidden).map(\.id)
        let visible = visibleWidgetsInReadingOrder(on: packed)

        if targetColumns == LayoutSchema.gridColumns {
            let placements = visible.map { LayoutPlacement(widgetId: $0.id, frame: $0.frame) }
            let totalRows = placements.map(\.frame.bottom).max() ?? 0
            return LayoutResponsiveResult(
                columns: targetColumns,
                totalRows: totalRows,
                placements: placements,
                hiddenWidgetIds: hiddenIds
            )
        }

        var placements: [LayoutPlacement] = []
        placements.reserveCapacity(visible.count)
        var occupied: [LayoutFrame] = []
        occupied.reserveCapacity(visible.count)

        for widget in visible {
            let constraints = effectiveConstraints(for: widget, columns: LayoutSchema.gridColumns)
            let minW = min(constraints.minW, targetColumns)
            let maxW = clamp(constraints.maxW ?? targetColumns, low: minW, high: targetColumns)
            // Integer half-up scaling guarantees identical width rounding in Swift and JavaScript.
            let scaledW = max(1, (widget.frame.w * targetColumns + (LayoutSchema.gridColumns / 2)) / LayoutSchema.gridColumns)
            let targetW = clamp(scaledW, low: minW, high: maxW)

            let targetH: Int
            if let maxH = constraints.maxH {
                targetH = clamp(widget.frame.h, low: constraints.minH, high: max(constraints.minH, maxH))
            } else {
                targetH = max(constraints.minH, widget.frame.h)
            }

            let slot = findFirstOpenSlot(occupied: occupied, width: targetW, height: targetH, columns: targetColumns)
            occupied.append(slot)
            placements.append(LayoutPlacement(widgetId: widget.id, frame: slot))
        }

        let totalRows = occupied.map(\.bottom).max() ?? 0
        return LayoutResponsiveResult(
            columns: targetColumns,
            totalRows: totalRows,
            placements: placements,
            hiddenWidgetIds: hiddenIds
        )
    }

    // MARK: - Validation & Normalization

    static func validate(_ document: LayoutDocument) -> [LayoutValidationIssue] {
        var issues: [LayoutValidationIssue] = []

        if document.schemaVersion != LayoutSchema.currentVersion {
            issues.append(LayoutValidationIssue(
                code: "unsupported_schema_version",
                path: "schemaVersion",
                message: "Expected schemaVersion \(LayoutSchema.currentVersion), got \(document.schemaVersion)."
            ))
        }
        if document.documentId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            issues.append(LayoutValidationIssue(
                code: "empty_document_id",
                path: "documentId",
                message: "documentId must not be empty."
            ))
        }
        if document.profiles.isEmpty {
            issues.append(LayoutValidationIssue(
                code: "empty_profiles",
                path: "profiles",
                message: "Document must contain at least one profile."
            ))
            return issues
        }

        var seenProfileIds = Set<String>()
        var seenWidgetIds = Set<String>()

        for (pIndex, profile) in document.profiles.enumerated() {
            let pPath = "profiles[\(pIndex)]"
            if !seenProfileIds.insert(profile.id).inserted {
                issues.append(LayoutValidationIssue(
                    code: "duplicate_profile_id",
                    path: "\(pPath).id",
                    message: "Duplicate profile id '\(profile.id)'."
                ))
            }
            if profile.screens.isEmpty {
                issues.append(LayoutValidationIssue(
                    code: "empty_screens",
                    path: "\(pPath).screens",
                    message: "Profile '\(profile.id)' must contain at least one screen."
                ))
                continue
            }
            if !profile.screens.contains(where: { $0.id == profile.activeScreenId }) {
                issues.append(LayoutValidationIssue(
                    code: "missing_active_screen",
                    path: "\(pPath).activeScreenId",
                    message: "activeScreenId '\(profile.activeScreenId)' does not exist in profile '\(profile.id)'."
                ))
            }

            var seenScreenIds = Set<String>()
            for (sIndex, screen) in profile.screens.enumerated() {
                let sPath = "\(pPath).screens[\(sIndex)]"
                if !seenScreenIds.insert(screen.id).inserted {
                    issues.append(LayoutValidationIssue(
                        code: "duplicate_screen_id",
                        path: "\(sPath).id",
                        message: "Duplicate screen id '\(screen.id)' in profile '\(profile.id)'."
                    ))
                }

                if screen.kind == .shelf {
                    if let shelf = screen.shelf {
                        if shelf.compactColumns < 1 || shelf.expandedColumns < shelf.compactColumns || shelf.retentionDays < 0 {
                            issues.append(LayoutValidationIssue(
                                code: "invalid_shelf_semantics",
                                path: "\(sPath).shelf",
                                message: "Shelf screen '\(screen.id)' has invalid column or retention settings."
                            ))
                        }
                    } else {
                        issues.append(LayoutValidationIssue(
                            code: "missing_shelf_semantics",
                            path: "\(sPath).shelf",
                            message: "Shelf screen '\(screen.id)' is missing shelf semantics."
                        ))
                    }
                    if !screen.widgets.isEmpty {
                        issues.append(LayoutValidationIssue(
                            code: "shelf_has_widgets",
                            path: "\(sPath).widgets",
                            message: "Shelf screen '\(screen.id)' cannot contain grid widgets."
                        ))
                    }
                    if !screen.groups.isEmpty {
                        issues.append(LayoutValidationIssue(
                            code: "shelf_has_groups",
                            path: "\(sPath).groups",
                            message: "Shelf screen '\(screen.id)' cannot contain widget groups."
                        ))
                    }
                    continue
                }

                if screen.grid.columns != LayoutSchema.gridColumns {
                    issues.append(LayoutValidationIssue(
                        code: "invalid_grid_columns",
                        path: "\(sPath).grid.columns",
                        message: "Grid screen '\(screen.id)' must use \(LayoutSchema.gridColumns) columns."
                    ))
                }

                var screenWidgetIds = Set<String>()
                var visibleWidgets: [(index: Int, widget: LayoutWidget)] = []

                for (wIndex, widget) in screen.widgets.enumerated() {
                    let wPath = "\(sPath).widgets[\(wIndex)]"
                    if !seenWidgetIds.insert(widget.id).inserted {
                        issues.append(LayoutValidationIssue(
                            code: "duplicate_widget_id",
                            path: "\(wPath).id",
                            message: "Duplicate widget id '\(widget.id)'."
                        ))
                    }
                    screenWidgetIds.insert(widget.id)

                    let constraints = effectiveConstraints(for: widget)
                    if widget.frame.x < 0 || widget.frame.y < 0 || widget.frame.right > LayoutSchema.gridColumns {
                        issues.append(LayoutValidationIssue(
                            code: "frame_out_of_bounds",
                            path: "\(wPath).frame",
                            message: "Widget '\(widget.id)' frame exceeds 12-column grid bounds."
                        ))
                    }
                    if widget.frame.w < constraints.minW || widget.frame.h < constraints.minH {
                        issues.append(LayoutValidationIssue(
                            code: "frame_below_minimum",
                            path: "\(wPath).frame",
                            message: "Widget '\(widget.id)' is smaller than minimum size \(constraints.minW)x\(constraints.minH)."
                        ))
                    }
                    if let maxW = constraints.maxW, widget.frame.w > maxW {
                        issues.append(LayoutValidationIssue(
                            code: "frame_above_maximum",
                            path: "\(wPath).frame",
                            message: "Widget '\(widget.id)' exceeds maximum width \(maxW)."
                        ))
                    }
                    if let maxH = constraints.maxH, widget.frame.h > maxH {
                        issues.append(LayoutValidationIssue(
                            code: "frame_above_maximum",
                            path: "\(wPath).frame",
                            message: "Widget '\(widget.id)' exceeds maximum height \(maxH)."
                        ))
                    }

                    if !widget.hidden {
                        visibleWidgets.append((wIndex, widget))
                    }
                }

                for i in 0..<visibleWidgets.count {
                    for j in (i + 1)..<visibleWidgets.count {
                        let a = visibleWidgets[i].widget
                        let b = visibleWidgets[j].widget
                        if a.frame.intersects(b.frame) {
                            issues.append(LayoutValidationIssue(
                                code: "overlapping_widgets",
                                path: "\(sPath).widgets",
                                message: "Visible widgets '\(a.id)' and '\(b.id)' overlap."
                            ))
                        }
                    }
                }

                var seenGroupIds = Set<String>()
                var assignedWidgets = Set<String>()
                for (gIndex, group) in screen.groups.enumerated() {
                    let gPath = "\(sPath).groups[\(gIndex)]"
                    if !seenGroupIds.insert(group.id).inserted {
                        issues.append(LayoutValidationIssue(
                            code: "duplicate_group_id",
                            path: "\(gPath).id",
                            message: "Duplicate group id '\(group.id)' on screen '\(screen.id)'."
                        ))
                    }
                    if group.widgetIds.isEmpty {
                        issues.append(LayoutValidationIssue(
                            code: "empty_group",
                            path: "\(gPath).widgetIds",
                            message: "Group '\(group.id)' has no member widgets."
                        ))
                    }
                    for memberId in group.widgetIds {
                        if !screenWidgetIds.contains(memberId) {
                            issues.append(LayoutValidationIssue(
                                code: "dangling_group_member",
                                path: "\(gPath).widgetIds",
                                message: "Group '\(group.id)' references missing widget '\(memberId)'."
                            ))
                        }
                        if !assignedWidgets.insert(memberId).inserted {
                            issues.append(LayoutValidationIssue(
                                code: "widget_in_multiple_groups",
                                path: "\(gPath).widgetIds",
                                message: "Widget '\(memberId)' belongs to more than one group on screen '\(screen.id)'."
                            ))
                        }
                    }
                }
            }
        }

        if !document.profiles.contains(where: { $0.id == document.activeProfileId }) {
            issues.append(LayoutValidationIssue(
                code: "missing_active_profile",
                path: "activeProfileId",
                message: "activeProfileId '\(document.activeProfileId)' does not exist."
            ))
        }

        return issues
    }

    /// Produces a canonical, valid layout document with clamped bounds, deduplicated groups,
    /// preserved Shelf invariants, and zero overlapping visible widgets.
    static func normalize(_ document: LayoutDocument) -> LayoutDocument {
        var next = document
        next.schemaVersion = LayoutSchema.currentVersion
        if next.documentId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            next.documentId = "layout-default"
        }
        if next.profiles.isEmpty {
            return LayoutDocument(
                schemaVersion: LayoutSchema.currentVersion,
                documentId: next.documentId,
                activeProfileId: "profile-default",
                profiles: [
                    LayoutProfile(
                        id: "profile-default",
                        name: "Default",
                        activeScreenId: "screen-main",
                        screens: [
                            LayoutScreen(
                                id: "screen-main",
                                name: "Main",
                                kind: .grid,
                                builtInRole: .dashboard
                            )
                        ]
                    )
                ]
            )
        }

        var usedProfileIds = Set<String>()
        var usedWidgetIds = Set<String>()

        for pIndex in next.profiles.indices {
            var profile = next.profiles[pIndex]
            let profileId = nextStableId(
                base: profile.id.isEmpty ? "profile" : profile.id,
                existingIds: usedProfileIds
            )
            usedProfileIds.insert(profileId)
            profile.id = profileId

            if profile.screens.isEmpty {
                profile.screens = [
                    LayoutScreen(
                        id: "screen-main",
                        name: "Main",
                        kind: .grid,
                        builtInRole: .dashboard
                    )
                ]
            }

            var usedScreenIds = Set<String>()
            for sIndex in profile.screens.indices {
                var screen = profile.screens[sIndex]
                let screenId = nextStableId(
                    base: screen.id.isEmpty ? "screen" : screen.id,
                    existingIds: usedScreenIds
                )
                usedScreenIds.insert(screenId)
                screen.id = screenId

                if screen.kind == .shelf {
                    screen.widgets = []
                    screen.groups = []
                    screen.shelf = normalizeShelf(screen.shelf)
                    profile.screens[sIndex] = screen
                    continue
                }

                screen.grid.columns = LayoutSchema.gridColumns

                // Ensure globally unique widget IDs while preserving group references when remapped.
                var remappedIds: [String: String] = [:]
                for wIndex in screen.widgets.indices {
                    let oldId = screen.widgets[wIndex].id
                    let newId = nextStableId(
                        base: oldId.isEmpty ? "widget" : oldId,
                        existingIds: usedWidgetIds
                    )
                    usedWidgetIds.insert(newId)
                    screen.widgets[wIndex].id = newId
                    if remappedIds[oldId] == nil {
                        remappedIds[oldId] = newId
                    }
                    if let c = screen.widgets[wIndex].constraints {
                        screen.widgets[wIndex].constraints = effectiveConstraints(
                            for: LayoutWidget(
                                id: newId,
                                kind: screen.widgets[wIndex].kind,
                                source: screen.widgets[wIndex].source,
                                frame: screen.widgets[wIndex].frame,
                                constraints: c
                            )
                        )
                    }
                }

                let validWidgetIds = Set(screen.widgets.map(\.id))
                var usedGroupIds = Set<String>()
                var claimedWidgets = Set<String>()
                var cleanedGroups: [LayoutWidgetGroup] = []

                for var group in screen.groups {
                    group.id = nextStableId(
                        base: group.id.isEmpty ? "group" : group.id,
                        existingIds: usedGroupIds
                    )
                    usedGroupIds.insert(group.id)
                    var members: [String] = []
                    for rawId in group.widgetIds {
                        let resolved = remappedIds[rawId] ?? rawId
                        if validWidgetIds.contains(resolved), !claimedWidgets.contains(resolved) {
                            claimedWidgets.insert(resolved)
                            members.append(resolved)
                        }
                    }
                    if !members.isEmpty {
                        group.widgetIds = members
                        cleanedGroups.append(group)
                    }
                }
                screen.groups = cleanedGroups
                profile.screens[sIndex] = packScreen(screen)
            }

            if !profile.screens.contains(where: { $0.id == profile.activeScreenId }) {
                profile.activeScreenId = profile.screens[0].id
            }
            next.profiles[pIndex] = profile
        }

        if !next.profiles.contains(where: { $0.id == next.activeProfileId }) {
            next.activeProfileId = next.profiles[0].id
        }

        return next
    }

    // MARK: - Theme Reference Cascade

    /// Resolves effective theme reference fields cascading: widget -> group -> screen -> profile.
    static func resolveTheme(
        document: LayoutDocument,
        profileId: String,
        screenId: String? = nil,
        widgetId: String? = nil
    ) -> LayoutThemeReference? {
        guard let profile = document.profiles.first(where: { $0.id == profileId }) else { return nil }
        var resolved = profile.themeRef

        if let screenId, let screen = profile.screens.first(where: { $0.id == screenId }) {
            resolved = mergeTheme(base: resolved, override: screen.themeRef)
            if let widgetId {
                if let group = screen.groups.first(where: { $0.widgetIds.contains(widgetId) }) {
                    resolved = mergeTheme(base: resolved, override: group.themeRef)
                }
                if let widget = screen.widgets.first(where: { $0.id == widgetId }) {
                    resolved = mergeTheme(base: resolved, override: widget.themeRef)
                }
            }
        }
        return resolved?.isEmpty == true ? nil : resolved
    }

    private static func mergeTheme(
        base: LayoutThemeReference?,
        override: LayoutThemeReference?
    ) -> LayoutThemeReference? {
        guard let override else { return base }
        guard let base else { return override }
        return LayoutThemeReference(
            themeId: override.themeId ?? base.themeId,
            appearance: override.appearance ?? base.appearance,
            surfaceToken: override.surfaceToken ?? base.surfaceToken
        )
    }

    // MARK: - Widget Operations

    static func addWidget(
        to document: LayoutDocument,
        profileId: String,
        screenId: String,
        widget: LayoutWidget,
        autoPlace: Bool = false
    ) throws -> LayoutDocument {
        let existingIds = allWidgetIds(in: document)
        if existingIds.contains(widget.id) {
            throw LayoutError.duplicateId(widget.id)
        }
        return try mutateGridScreen(document, profileId: profileId, screenId: screenId) { screen in
            var added = widget
            let constraints = effectiveConstraints(for: added)
            var clamped = clampFrame(added.frame, constraints: constraints)
            if autoPlace && !added.hidden {
                let occupied = screen.widgets.filter { !$0.hidden }.map(\.frame)
                clamped = findFirstOpenSlot(occupied: occupied, width: clamped.w, height: clamped.h)
            }
            added.frame = clamped
            screen.widgets.append(added)
            screen = packScreen(screen, pinnedWidgetIds: added.hidden ? [] : [added.id])
        }
    }

    static func removeWidget(
        from document: LayoutDocument,
        profileId: String,
        screenId: String,
        widgetId: String
    ) throws -> LayoutDocument {
        try mutateGridScreen(document, profileId: profileId, screenId: screenId) { screen in
            guard let index = screen.widgets.firstIndex(where: { $0.id == widgetId }) else {
                throw LayoutError.widgetNotFound(widgetId)
            }
            screen.widgets.remove(at: index)
            detachWidgetFromGroups(widgetId, on: &screen)
            screen = packScreen(screen)
        }
    }

    static func updateWidget(
        in document: LayoutDocument,
        profileId: String,
        screenId: String,
        widgetId: String,
        mutate: (inout LayoutWidget) -> Void
    ) throws -> LayoutDocument {
        try mutateGridScreen(document, profileId: profileId, screenId: screenId) { screen in
            guard let index = screen.widgets.firstIndex(where: { $0.id == widgetId }) else {
                throw LayoutError.widgetNotFound(widgetId)
            }
            var updated = screen.widgets[index]
            let originalId = updated.id
            mutate(&updated)
            updated.id = originalId
            screen.widgets[index] = updated
            screen = packScreen(screen, pinnedWidgetIds: updated.hidden ? [] : [originalId])
        }
    }

    static func moveWidget(
        in document: LayoutDocument,
        profileId: String,
        screenId: String,
        widgetId: String,
        x: Int,
        y: Int
    ) throws -> LayoutDocument {
        try mutateGridScreen(document, profileId: profileId, screenId: screenId) { screen in
            guard let index = screen.widgets.firstIndex(where: { $0.id == widgetId }) else {
                throw LayoutError.widgetNotFound(widgetId)
            }
            if screen.widgets[index].locked {
                throw LayoutError.widgetLocked(widgetId)
            }
            var widget = screen.widgets[index]
            let constraints = effectiveConstraints(for: widget)
            widget.frame = clampFrame(
                LayoutFrame(x: x, y: y, w: widget.frame.w, h: widget.frame.h),
                constraints: constraints
            )
            screen.widgets[index] = widget
            screen = packScreen(screen, pinnedWidgetIds: widget.hidden ? [] : [widgetId])
        }
    }

    static func resizeWidget(
        in document: LayoutDocument,
        profileId: String,
        screenId: String,
        widgetId: String,
        w: Int,
        h: Int,
        x: Int? = nil,
        y: Int? = nil
    ) throws -> LayoutDocument {
        try mutateGridScreen(document, profileId: profileId, screenId: screenId) { screen in
            guard let index = screen.widgets.firstIndex(where: { $0.id == widgetId }) else {
                throw LayoutError.widgetNotFound(widgetId)
            }
            if screen.widgets[index].locked {
                throw LayoutError.widgetLocked(widgetId)
            }
            var widget = screen.widgets[index]
            let constraints = effectiveConstraints(for: widget)
            widget.frame = clampFrame(
                LayoutFrame(x: x ?? widget.frame.x, y: y ?? widget.frame.y, w: w, h: h),
                constraints: constraints
            )
            screen.widgets[index] = widget
            screen = packScreen(screen, pinnedWidgetIds: widget.hidden ? [] : [widgetId])
        }
    }

    /// Duplicates a widget with an independent stable instance ID while keeping the same opaque source reference.
    static func duplicateWidget(
        in document: LayoutDocument,
        profileId: String,
        screenId: String,
        widgetId: String,
        newWidgetId: String? = nil,
        joinSourceGroup: Bool = true
    ) throws -> (document: LayoutDocument, duplicatedWidgetId: String) {
        let existingIds = allWidgetIds(in: document)
        let copyId: String
        if let explicit = newWidgetId {
            if existingIds.contains(explicit) {
                throw LayoutError.duplicateId(explicit)
            }
            copyId = explicit
        } else {
            copyId = nextStableId(base: "\(widgetId)-copy", existingIds: existingIds)
        }

        let updated = try mutateGridScreen(document, profileId: profileId, screenId: screenId) { screen in
            guard let original = screen.widgets.first(where: { $0.id == widgetId }) else {
                throw LayoutError.widgetNotFound(widgetId)
            }

            let visibleFrames = screen.widgets.filter { !$0.hidden }.map(\.frame)
            let rightCandidate = LayoutFrame(
                x: original.frame.right,
                y: original.frame.y,
                w: original.frame.w,
                h: original.frame.h
            )
            let copyFrame: LayoutFrame
            if rightCandidate.right <= LayoutSchema.gridColumns,
               !visibleFrames.contains(where: { $0.intersects(rightCandidate) }) {
                copyFrame = rightCandidate
            } else {
                copyFrame = LayoutFrame(
                    x: original.frame.x,
                    y: original.frame.bottom,
                    w: original.frame.w,
                    h: original.frame.h
                )
            }

            let duplicate = LayoutWidget(
                id: copyId,
                kind: original.kind,
                title: original.title,
                source: original.source,
                frame: copyFrame,
                constraints: original.constraints,
                hidden: false,
                locked: false,
                themeRef: original.themeRef,
                options: original.options
            )

            screen.widgets.append(duplicate)

            if joinSourceGroup,
               let groupIndex = screen.groups.firstIndex(where: { $0.widgetIds.contains(widgetId) }),
               let memberPos = screen.groups[groupIndex].widgetIds.firstIndex(of: widgetId) {
                screen.groups[groupIndex].widgetIds.insert(copyId, at: memberPos + 1)
            }

            let pinned = original.hidden ? [copyId] : [original.id, copyId]
            screen = packScreen(screen, pinnedWidgetIds: pinned)
        }

        return (updated, copyId)
    }

    static func setWidgetHidden(
        in document: LayoutDocument,
        profileId: String,
        screenId: String,
        widgetId: String,
        hidden: Bool
    ) throws -> LayoutDocument {
        try mutateGridScreen(document, profileId: profileId, screenId: screenId) { screen in
            guard let index = screen.widgets.firstIndex(where: { $0.id == widgetId }) else {
                throw LayoutError.widgetNotFound(widgetId)
            }
            if screen.widgets[index].hidden == hidden { return }
            screen.widgets[index].hidden = hidden
            screen = packScreen(screen, pinnedWidgetIds: hidden ? [] : [widgetId])
        }
    }

    /// Transfers a widget instance (preserving its stable ID) to another grid screen, optionally in another profile.
    static func transferWidget(
        in document: LayoutDocument,
        widgetId: String,
        fromProfileId: String,
        fromScreenId: String,
        toProfileId: String,
        toScreenId: String,
        targetPosition: (x: Int, y: Int)? = nil
    ) throws -> LayoutDocument {
        var next = document

        guard let srcProfileIdx = next.profiles.firstIndex(where: { $0.id == fromProfileId }) else {
            throw LayoutError.profileNotFound(fromProfileId)
        }
        guard let srcScreenIdx = next.profiles[srcProfileIdx].screens.firstIndex(where: { $0.id == fromScreenId }) else {
            throw LayoutError.screenNotFound(fromScreenId)
        }
        let srcScreen = next.profiles[srcProfileIdx].screens[srcScreenIdx]
        guard srcScreen.kind == .grid else {
            throw LayoutError.incompatibleScreenKind(screenId: fromScreenId, expected: .grid, actual: srcScreen.kind)
        }
        guard let dstProfileIdx = next.profiles.firstIndex(where: { $0.id == toProfileId }) else {
            throw LayoutError.profileNotFound(toProfileId)
        }
        guard let dstScreenIdx = next.profiles[dstProfileIdx].screens.firstIndex(where: { $0.id == toScreenId }) else {
            throw LayoutError.screenNotFound(toScreenId)
        }
        let dstScreen = next.profiles[dstProfileIdx].screens[dstScreenIdx]
        guard dstScreen.kind == .grid else {
            throw LayoutError.incompatibleScreenKind(screenId: toScreenId, expected: .grid, actual: dstScreen.kind)
        }
        guard let widgetIdx = srcScreen.widgets.firstIndex(where: { $0.id == widgetId }) else {
            throw LayoutError.widgetNotFound(widgetId)
        }

        if fromProfileId == toProfileId && fromScreenId == toScreenId {
            if let pos = targetPosition {
                return try moveWidget(in: next, profileId: fromProfileId, screenId: fromScreenId, widgetId: widgetId, x: pos.x, y: pos.y)
            }
            return next
        }

        // Remove from source screen and source group.
        var mutableSrc = next.profiles[srcProfileIdx].screens[srcScreenIdx]
        var movedWidget = mutableSrc.widgets.remove(at: widgetIdx)
        detachWidgetFromGroups(widgetId, on: &mutableSrc)
        next.profiles[srcProfileIdx].screens[srcScreenIdx] = packScreen(mutableSrc)

        // Place onto destination screen.
        var mutableDst = next.profiles[dstProfileIdx].screens[dstScreenIdx]
        let constraints = effectiveConstraints(for: movedWidget)
        if let pos = targetPosition {
            movedWidget.frame = clampFrame(
                LayoutFrame(x: pos.x, y: pos.y, w: movedWidget.frame.w, h: movedWidget.frame.h),
                constraints: constraints
            )
            mutableDst.widgets.append(movedWidget)
            next.profiles[dstProfileIdx].screens[dstScreenIdx] = packScreen(
                mutableDst,
                pinnedWidgetIds: movedWidget.hidden ? [] : [movedWidget.id]
            )
        } else {
            let clamped = clampFrame(movedWidget.frame, constraints: constraints)
            if !movedWidget.hidden {
                let occupied = mutableDst.widgets.filter { !$0.hidden }.map(\.frame)
                movedWidget.frame = findFirstOpenSlot(occupied: occupied, width: clamped.w, height: clamped.h)
            } else {
                movedWidget.frame = clamped
            }
            mutableDst.widgets.append(movedWidget)
            next.profiles[dstProfileIdx].screens[dstScreenIdx] = packScreen(
                mutableDst,
                pinnedWidgetIds: movedWidget.hidden ? [] : [movedWidget.id]
            )
        }

        return next
    }

    // MARK: - Group Operations

    /// Groups widgets on a grid screen under a named group. Detaches members from prior groups to maintain a partition.
    static func groupWidgets(
        in document: LayoutDocument,
        profileId: String,
        screenId: String,
        widgetIds: [String],
        name: String,
        groupId: String? = nil,
        themeRef: LayoutThemeReference? = nil
    ) throws -> (document: LayoutDocument, groupId: String) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw LayoutError.invalidName("Group name must not be empty.")
        }

        var uniqueMembers: [String] = []
        var seen = Set<String>()
        for id in widgetIds where seen.insert(id).inserted {
            uniqueMembers.append(id)
        }
        guard !uniqueMembers.isEmpty else {
            throw LayoutError.invalidGroupMembers("At least one widget id is required to form a group.")
        }

        var assignedGroupId = ""
        let updated = try mutateGridScreen(document, profileId: profileId, screenId: screenId) { screen in
            let validIds = Set(screen.widgets.map(\.id))
            for id in uniqueMembers where !validIds.contains(id) {
                throw LayoutError.widgetNotFound(id)
            }

            let existingGroupIds = allGroupIds(in: screen)
            if let explicit = groupId {
                if existingGroupIds.contains(explicit) {
                    throw LayoutError.duplicateId(explicit)
                }
                assignedGroupId = explicit
            } else {
                assignedGroupId = nextStableId(base: "group", existingIds: existingGroupIds)
            }

            for memberId in uniqueMembers {
                detachWidgetFromGroups(memberId, on: &screen)
            }

            screen.groups.append(LayoutWidgetGroup(
                id: assignedGroupId,
                name: trimmedName,
                widgetIds: uniqueMembers,
                collapsed: false,
                themeRef: themeRef
            ))
        }

        return (updated, assignedGroupId)
    }

    static func ungroup(
        in document: LayoutDocument,
        profileId: String,
        screenId: String,
        groupId: String
    ) throws -> LayoutDocument {
        try mutateGridScreen(document, profileId: profileId, screenId: screenId) { screen in
            guard let index = screen.groups.firstIndex(where: { $0.id == groupId }) else {
                throw LayoutError.groupNotFound(groupId)
            }
            screen.groups.remove(at: index)
        }
    }

    static func addWidgetsToGroup(
        in document: LayoutDocument,
        profileId: String,
        screenId: String,
        groupId: String,
        widgetIds: [String]
    ) throws -> LayoutDocument {
        try mutateGridScreen(document, profileId: profileId, screenId: screenId) { screen in
            guard screen.groups.contains(where: { $0.id == groupId }) else {
                throw LayoutError.groupNotFound(groupId)
            }
            let validIds = Set(screen.widgets.map(\.id))
            var uniqueAdditions: [String] = []
            var seen = Set<String>()
            for id in widgetIds where seen.insert(id).inserted {
                guard validIds.contains(id) else { throw LayoutError.widgetNotFound(id) }
                uniqueAdditions.append(id)
            }

            // Detach from other groups first, keeping the target group alive.
            for idx in screen.groups.indices where screen.groups[idx].id != groupId {
                screen.groups[idx].widgetIds.removeAll { seen.contains($0) }
            }
            screen.groups.removeAll { $0.id != groupId && $0.widgetIds.isEmpty }

            guard let targetIdx = screen.groups.firstIndex(where: { $0.id == groupId }) else {
                throw LayoutError.groupNotFound(groupId)
            }
            for id in uniqueAdditions where !screen.groups[targetIdx].widgetIds.contains(id) {
                screen.groups[targetIdx].widgetIds.append(id)
            }
        }
    }

    static func removeWidgetsFromGroup(
        in document: LayoutDocument,
        profileId: String,
        screenId: String,
        groupId: String,
        widgetIds: [String]
    ) throws -> LayoutDocument {
        try mutateGridScreen(document, profileId: profileId, screenId: screenId) { screen in
            guard let index = screen.groups.firstIndex(where: { $0.id == groupId }) else {
                throw LayoutError.groupNotFound(groupId)
            }
            let toRemove = Set(widgetIds)
            screen.groups[index].widgetIds.removeAll { toRemove.contains($0) }
            if screen.groups[index].widgetIds.isEmpty {
                screen.groups.remove(at: index)
            }
        }
    }

    static func updateGroup(
        in document: LayoutDocument,
        profileId: String,
        screenId: String,
        groupId: String,
        name: String? = nil,
        collapsed: Bool? = nil,
        themeRef: LayoutThemeReference?? = nil
    ) throws -> LayoutDocument {
        try mutateGridScreen(document, profileId: profileId, screenId: screenId) { screen in
            guard let index = screen.groups.firstIndex(where: { $0.id == groupId }) else {
                throw LayoutError.groupNotFound(groupId)
            }
            if let name {
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else {
                    throw LayoutError.invalidName("Group name must not be empty.")
                }
                screen.groups[index].name = trimmed
            }
            if let collapsed {
                screen.groups[index].collapsed = collapsed
            }
            if let themeRef {
                screen.groups[index].themeRef = themeRef
            }
        }
    }

    /// Moves all visible widgets of a group together while preserving their relative offsets.
    static func moveGroup(
        in document: LayoutDocument,
        profileId: String,
        screenId: String,
        groupId: String,
        deltaX: Int,
        deltaY: Int
    ) throws -> LayoutDocument {
        try mutateGridScreen(document, profileId: profileId, screenId: screenId) { screen in
            guard let group = screen.groups.first(where: { $0.id == groupId }) else {
                throw LayoutError.groupNotFound(groupId)
            }
            let memberSet = Set(group.widgetIds)
            let visibleMembers = screen.widgets.filter { memberSet.contains($0.id) && !$0.hidden }
            guard !visibleMembers.isEmpty else { return }

            if let locked = visibleMembers.first(where: \.locked) {
                throw LayoutError.widgetLocked(locked.id)
            }

            let minX = visibleMembers.map(\.frame.x).min() ?? 0
            let maxRight = visibleMembers.map(\.frame.right).max() ?? 0
            let minY = visibleMembers.map(\.frame.y).min() ?? 0

            let clampedDX = clamp(deltaX, low: -minX, high: LayoutSchema.gridColumns - maxRight)
            let clampedDY = max(deltaY, -minY)

            for index in screen.widgets.indices where memberSet.contains(screen.widgets[index].id) && !screen.widgets[index].hidden {
                screen.widgets[index].frame.x += clampedDX
                screen.widgets[index].frame.y += clampedDY
            }

            let pinnedIds = screen.widgets
                .filter { memberSet.contains($0.id) && !$0.hidden }
                .sorted(by: readingOrderLess)
                .map(\.id)

            screen = packScreen(screen, pinnedWidgetIds: pinnedIds)
        }
    }

    // MARK: - Screen Operations

    static func addScreen(
        to document: LayoutDocument,
        profileId: String,
        screen: LayoutScreen,
        activate: Bool = false
    ) throws -> LayoutDocument {
        let trimmed = screen.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LayoutError.invalidName("Screen name must not be empty.")
        }
        return try mutateProfile(document, profileId: profileId) { profile in
            if profile.screens.contains(where: { $0.id == screen.id }) {
                throw LayoutError.duplicateId(screen.id)
            }
            let existingWidgets = allWidgetIds(in: document)
            for widget in screen.widgets where existingWidgets.contains(widget.id) {
                throw LayoutError.duplicateId(widget.id)
            }
            var prepared = screen
            prepared.name = trimmed
            prepared = packScreen(prepared)
            profile.screens.append(prepared)
            if activate {
                profile.activeScreenId = prepared.id
            }
        }
    }

    static func removeScreen(
        from document: LayoutDocument,
        profileId: String,
        screenId: String
    ) throws -> LayoutDocument {
        try mutateProfile(document, profileId: profileId) { profile in
            guard let index = profile.screens.firstIndex(where: { $0.id == screenId }) else {
                throw LayoutError.screenNotFound(screenId)
            }
            guard profile.screens.count > 1 else {
                throw LayoutError.emptyScreens(profileId)
            }
            profile.screens.remove(at: index)
            if profile.activeScreenId == screenId {
                profile.activeScreenId = profile.screens[min(index, profile.screens.count - 1)].id
            }
        }
    }

    static func renameScreen(
        in document: LayoutDocument,
        profileId: String,
        screenId: String,
        name: String
    ) throws -> LayoutDocument {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LayoutError.invalidName("Screen name must not be empty.")
        }
        return try mutateScreen(document, profileId: profileId, screenId: screenId) { screen in
            screen.name = trimmed
        }
    }

    static func reorderScreens(
        in document: LayoutDocument,
        profileId: String,
        screenIds: [String]
    ) throws -> LayoutDocument {
        try mutateProfile(document, profileId: profileId) { profile in
            var byId: [String: LayoutScreen] = [:]
            for screen in profile.screens { byId[screen.id] = screen }

            var ordered: [LayoutScreen] = []
            var seen = Set<String>()
            for id in screenIds where seen.insert(id).inserted {
                guard let screen = byId[id] else { throw LayoutError.screenNotFound(id) }
                ordered.append(screen)
            }
            for screen in profile.screens where !seen.contains(screen.id) {
                ordered.append(screen)
            }
            profile.screens = ordered
        }
    }

    static func setActiveScreen(
        in document: LayoutDocument,
        profileId: String,
        screenId: String
    ) throws -> LayoutDocument {
        try mutateProfile(document, profileId: profileId) { profile in
            guard profile.screens.contains(where: { $0.id == screenId }) else {
                throw LayoutError.screenNotFound(screenId)
            }
            profile.activeScreenId = screenId
        }
    }

    static func duplicateScreen(
        in document: LayoutDocument,
        profileId: String,
        screenId: String,
        newName: String? = nil,
        newScreenId: String? = nil,
        activate: Bool = false
    ) throws -> (document: LayoutDocument, screenId: String) {
        var usedWidgetIds = allWidgetIds(in: document)
        var createdScreenId = ""

        let updated = try mutateProfile(document, profileId: profileId) { profile in
            guard let source = profile.screens.first(where: { $0.id == screenId }) else {
                throw LayoutError.screenNotFound(screenId)
            }

            let existingScreenIds = allScreenIds(in: profile)
            if let explicit = newScreenId {
                if existingScreenIds.contains(explicit) { throw LayoutError.duplicateId(explicit) }
                createdScreenId = explicit
            } else {
                createdScreenId = nextStableId(base: "\(screenId)-copy", existingIds: existingScreenIds)
            }

            let targetName = (newName ?? "\(source.name) Copy").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !targetName.isEmpty else {
                throw LayoutError.invalidName("Screen name must not be empty.")
            }

            var widgetRemap: [String: String] = [:]
            let clonedWidgets = source.widgets.map { widget -> LayoutWidget in
                var copy = widget
                let nextId = nextStableId(base: "\(widget.id)-copy", existingIds: usedWidgetIds)
                usedWidgetIds.insert(nextId)
                widgetRemap[widget.id] = nextId
                copy.id = nextId
                return copy
            }

            var usedGroupIds = Set<String>()
            let clonedGroups = source.groups.map { group -> LayoutWidgetGroup in
                var copy = group
                copy.id = nextStableId(base: "\(group.id)-copy", existingIds: usedGroupIds)
                usedGroupIds.insert(copy.id)
                copy.widgetIds = group.widgetIds.compactMap { widgetRemap[$0] }
                return copy
            }

            let clonedScreen = LayoutScreen(
                id: createdScreenId,
                name: targetName,
                kind: source.kind,
                builtInRole: nil,
                icon: source.icon,
                themeRef: source.themeRef,
                grid: source.grid,
                widgets: clonedWidgets,
                groups: clonedGroups,
                shelf: source.kind == .shelf ? normalizeShelf(source.shelf) : source.shelf
            )

            profile.screens.append(packScreen(clonedScreen))
            if activate {
                profile.activeScreenId = createdScreenId
            }
        }

        return (updated, createdScreenId)
    }

    static func updateScreenTheme(
        in document: LayoutDocument,
        profileId: String,
        screenId: String,
        themeRef: LayoutThemeReference?
    ) throws -> LayoutDocument {
        try mutateScreen(document, profileId: profileId, screenId: screenId) { screen in
            screen.themeRef = themeRef?.isEmpty == true ? nil : themeRef
        }
    }

    static func updateScreenGrid(
        in document: LayoutDocument,
        profileId: String,
        screenId: String,
        packing: LayoutPackingMode? = nil,
        rowUnit: LayoutRowUnit? = nil
    ) throws -> LayoutDocument {
        try mutateGridScreen(document, profileId: profileId, screenId: screenId) { screen in
            if let packing { screen.grid.packing = packing }
            if let rowUnit { screen.grid.rowUnit = rowUnit }
            screen = packScreen(screen)
        }
    }

    static func updateShelfSemantics(
        in document: LayoutDocument,
        profileId: String,
        screenId: String,
        mutate: (inout ShelfSemantics) -> Void
    ) throws -> LayoutDocument {
        try mutateScreen(document, profileId: profileId, screenId: screenId) { screen in
            guard screen.kind == .shelf else {
                throw LayoutError.incompatibleScreenKind(screenId: screenId, expected: .shelf, actual: screen.kind)
            }
            var semantics = normalizeShelf(screen.shelf)
            mutate(&semantics)
            screen.shelf = normalizeShelf(semantics)
        }
    }

    // MARK: - Profile Operations

    static func addProfile(
        to document: LayoutDocument,
        profile: LayoutProfile,
        activate: Bool = false
    ) throws -> LayoutDocument {
        let trimmed = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LayoutError.invalidName("Profile name must not be empty.")
        }
        guard !profile.screens.isEmpty else {
            throw LayoutError.emptyScreens(profile.id)
        }
        if document.profiles.contains(where: { $0.id == profile.id }) {
            throw LayoutError.duplicateId(profile.id)
        }
        let existingWidgets = allWidgetIds(in: document)
        for screen in profile.screens {
            for widget in screen.widgets where existingWidgets.contains(widget.id) {
                throw LayoutError.duplicateId(widget.id)
            }
        }
        var next = document
        var added = profile
        added.name = trimmed
        added.screens = added.screens.map { packScreen($0) }
        if !added.screens.contains(where: { $0.id == added.activeScreenId }) {
            added.activeScreenId = added.screens[0].id
        }
        next.profiles.append(added)
        if activate {
            next.activeProfileId = added.id
        }
        return next
    }

    static func removeProfile(
        from document: LayoutDocument,
        profileId: String
    ) throws -> LayoutDocument {
        guard let index = document.profiles.firstIndex(where: { $0.id == profileId }) else {
            throw LayoutError.profileNotFound(profileId)
        }
        guard document.profiles.count > 1 else {
            throw LayoutError.emptyProfiles
        }
        var next = document
        next.profiles.remove(at: index)
        if next.activeProfileId == profileId {
            next.activeProfileId = next.profiles[min(index, next.profiles.count - 1)].id
        }
        return next
    }

    static func renameProfile(
        in document: LayoutDocument,
        profileId: String,
        name: String
    ) throws -> LayoutDocument {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LayoutError.invalidName("Profile name must not be empty.")
        }
        return try mutateProfile(document, profileId: profileId) { profile in
            profile.name = trimmed
        }
    }

    static func duplicateProfile(
        in document: LayoutDocument,
        profileId: String,
        newName: String? = nil,
        newProfileId: String? = nil,
        activate: Bool = false
    ) throws -> (document: LayoutDocument, profileId: String) {
        guard let source = document.profiles.first(where: { $0.id == profileId }) else {
            throw LayoutError.profileNotFound(profileId)
        }

        let existingProfileIds = allProfileIds(in: document)
        let copyProfileId: String
        if let explicit = newProfileId {
            if existingProfileIds.contains(explicit) { throw LayoutError.duplicateId(explicit) }
            copyProfileId = explicit
        } else {
            copyProfileId = nextStableId(base: "\(profileId)-copy", existingIds: existingProfileIds)
        }

        let targetName = (newName ?? "\(source.name) Copy").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !targetName.isEmpty else {
            throw LayoutError.invalidName("Profile name must not be empty.")
        }

        var usedWidgetIds = allWidgetIds(in: document)
        let clonedScreens = source.screens.map { screen -> LayoutScreen in
            var widgetRemap: [String: String] = [:]
            let widgets = screen.widgets.map { widget -> LayoutWidget in
                var copy = widget
                let nextId = nextStableId(base: "\(widget.id)-copy", existingIds: usedWidgetIds)
                usedWidgetIds.insert(nextId)
                widgetRemap[widget.id] = nextId
                copy.id = nextId
                return copy
            }
            let groups = screen.groups.map { group -> LayoutWidgetGroup in
                var copy = group
                copy.widgetIds = group.widgetIds.compactMap { widgetRemap[$0] }
                return copy
            }
            return LayoutScreen(
                id: screen.id,
                name: screen.name,
                kind: screen.kind,
                builtInRole: screen.builtInRole,
                icon: screen.icon,
                themeRef: screen.themeRef,
                grid: screen.grid,
                widgets: widgets,
                groups: groups,
                shelf: screen.kind == .shelf ? normalizeShelf(screen.shelf) : screen.shelf
            )
        }

        let clonedProfile = LayoutProfile(
            id: copyProfileId,
            name: targetName,
            activeScreenId: source.activeScreenId,
            themeRef: source.themeRef,
            screens: clonedScreens
        )

        var next = document
        next.profiles.append(clonedProfile)
        if activate {
            next.activeProfileId = copyProfileId
        }
        return (next, copyProfileId)
    }

    static func setActiveProfile(
        in document: LayoutDocument,
        profileId: String
    ) throws -> LayoutDocument {
        guard document.profiles.contains(where: { $0.id == profileId }) else {
            throw LayoutError.profileNotFound(profileId)
        }
        var next = document
        next.activeProfileId = profileId
        return next
    }

    static func updateProfileTheme(
        in document: LayoutDocument,
        profileId: String,
        themeRef: LayoutThemeReference?
    ) throws -> LayoutDocument {
        try mutateProfile(document, profileId: profileId) { profile in
            profile.themeRef = themeRef?.isEmpty == true ? nil : themeRef
        }
    }

    // MARK: - Internal Helpers

    private static func detachWidgetFromGroups(_ widgetId: String, on screen: inout LayoutScreen) {
        for index in screen.groups.indices {
            screen.groups[index].widgetIds.removeAll { $0 == widgetId }
        }
        screen.groups.removeAll { $0.widgetIds.isEmpty }
    }

    private static func mutateProfile(
        _ document: LayoutDocument,
        profileId: String,
        _ body: (inout LayoutProfile) throws -> Void
    ) throws -> LayoutDocument {
        guard let index = document.profiles.firstIndex(where: { $0.id == profileId }) else {
            throw LayoutError.profileNotFound(profileId)
        }
        var next = document
        try body(&next.profiles[index])
        return next
    }

    private static func mutateScreen(
        _ document: LayoutDocument,
        profileId: String,
        screenId: String,
        _ body: (inout LayoutScreen) throws -> Void
    ) throws -> LayoutDocument {
        try mutateProfile(document, profileId: profileId) { profile in
            guard let index = profile.screens.firstIndex(where: { $0.id == screenId }) else {
                throw LayoutError.screenNotFound(screenId)
            }
            try body(&profile.screens[index])
        }
    }

    private static func mutateGridScreen(
        _ document: LayoutDocument,
        profileId: String,
        screenId: String,
        _ body: (inout LayoutScreen) throws -> Void
    ) throws -> LayoutDocument {
        try mutateScreen(document, profileId: profileId, screenId: screenId) { screen in
            guard screen.kind == .grid else {
                throw LayoutError.incompatibleScreenKind(screenId: screenId, expected: .grid, actual: screen.kind)
            }
            try body(&screen)
        }
    }

    private static func clamp(_ value: Int, low: Int, high: Int) -> Int {
        min(max(value, low), high)
    }
}
