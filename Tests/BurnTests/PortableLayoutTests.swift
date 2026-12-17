import Foundation
import Testing
@testable import Burn

struct PortableLayoutTests {
    private static var fixturesDir: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("fixtures/layout", isDirectory: true)
    }

    private func loadFixtureData(_ name: String) throws -> Data {
        try Data(contentsOf: Self.fixturesDir.appendingPathComponent(name))
    }

    // MARK: - Fixtures & Round-Trip

    @Test func defaultFixturesMatchGeneratedDocumentsAndRoundTrip() throws {
        let macExpected = try LayoutCodec.decode(loadFixtureData("default-macos.json"))
        let macGenerated = LegacyLayoutConverter.defaultDocument(platform: .macos)
        #expect(macGenerated == macExpected)
        #expect(LayoutEngine.validate(macGenerated).isEmpty)

        let winExpected = try LayoutCodec.decode(loadFixtureData("default-windows.json"))
        let winGenerated = LegacyLayoutConverter.defaultDocument(platform: .windows)
        #expect(winGenerated == winExpected)
        #expect(LayoutEngine.validate(winGenerated).isEmpty)

        for file in ["default-macos.json", "default-windows.json", "multi-profile-studio.json"] {
            let raw = try loadFixtureData(file)
            let decoded = try LayoutCodec.decode(raw)
            #expect(LayoutEngine.validate(decoded).isEmpty, "Fixture \(file) has validation issues")
            let reencoded = try LayoutCodec.encode(decoded, pretty: true)
            let roundTripped = try LayoutCodec.decode(reencoded)
            #expect(roundTripped == decoded, "Round-trip mismatch for \(file)")
        }
    }

    @Test func studioFixtureCoversAllOpaqueSourceDomainsAndThemeCascade() throws {
        let doc = try LayoutCodec.decode(loadFixtureData("multi-profile-studio.json"))
        let studio = try #require(doc.profiles.first { $0.id == "profile-studio" })
        let command = try #require(studio.screens.first { $0.id == "screen-command" })

        let presentDomains = Set(command.widgets.map(\.source.domain))
        #expect(presentDomains == Set(LayoutSourceDomain.allCases))

        // Profile theme -> screen theme -> group theme -> widget theme cascade.
        let claudeTheme = LayoutEngine.resolveTheme(
            document: doc,
            profileId: "profile-studio",
            screenId: "screen-command",
            widgetId: "w-provider-claude"
        )
        #expect(claudeTheme == LayoutThemeReference(themeId: "obsidian", appearance: .dark, surfaceToken: "coral"))

        // Widget in group-accounts inherits group's surfaceToken + screen's theme/appearance.
        let acctTheme = LayoutEngine.resolveTheme(
            document: doc,
            profileId: "profile-studio",
            screenId: "screen-command",
            widgetId: "w-acct-alpha"
        )
        #expect(acctTheme == LayoutThemeReference(themeId: "obsidian", appearance: .dark, surfaceToken: "neutral"))

        // Shelf screen preserves explicit shelf semantics and inherits profile theme.
        let shelf = try #require(studio.screens.first { $0.id == "screen-shelf" })
        #expect(shelf.kind == .shelf)
        #expect(shelf.shelf == ShelfSemantics(
            expanded: true,
            compactColumns: 2,
            expandedColumns: 4,
            retentionDays: 14,
            captureEnabled: true,
            showFooterActions: true
        ))
        let shelfTheme = LayoutEngine.resolveTheme(
            document: doc,
            profileId: "profile-studio",
            screenId: "screen-shelf"
        )
        #expect(shelfTheme == LayoutThemeReference(themeId: "nyx", appearance: .system, surfaceToken: nil))
    }

    @Test func rejectsUnsupportedSchemaVersionsAndBrokenJSON() {
        #expect(throws: LayoutError.unsupportedSchemaVersion(2)) {
            try LayoutCodec.decode(#"{"schemaVersion":2,"documentId":"x","activeProfileId":"p","profiles":[]}"#)
        }
        #expect(throws: LayoutError.unsupportedSchemaVersion(0)) {
            try LayoutCodec.decode(#"{"schemaVersion":0,"documentId":"x","activeProfileId":"p","profiles":[]}"#)
        }
        #expect {
            try LayoutCodec.decode("{ not valid json")
        } throws: { error in
            if case .invalidJSON = error as? LayoutError { return true }
            return false
        }
    }

    // MARK: - 12-Column Packing & Responsive Projection

    @Test func packingResolvesOverlapsDeterministicallyAndRespectsPackingMode() {
        let widgets = [
            LayoutWidget(
                id: "w-b",
                kind: .providerTile,
                source: LayoutSourceRef(domain: .provider, targetId: "codex"),
                frame: LayoutFrame(x: 0, y: 0, w: 6, h: 2)
            ),
            LayoutWidget(
                id: "w-a",
                kind: .providerTile,
                source: LayoutSourceRef(domain: .provider, targetId: "claude"),
                frame: LayoutFrame(x: 0, y: 0, w: 6, h: 2)
            ),
            LayoutWidget(
                id: "w-c",
                kind: .spendSummary,
                source: LayoutSourceRef(domain: .spend, targetId: "summary"),
                frame: LayoutFrame(x: 0, y: 6, w: 12, h: 2)
            ),
        ]

        // Vertical compaction pulls w-c up to y=4 and tie-breaks w-a before w-b by id.
        let verticalScreen = LayoutScreen(
            id: "s-vert",
            name: "Vertical",
            grid: LayoutGridConfig(columns: 12, packing: .vertical, rowUnit: .standard),
            widgets: widgets
        )
        let packedVert = LayoutEngine.packScreen(verticalScreen)
        let vertFrames = Dictionary(uniqueKeysWithValues: packedVert.widgets.map { ($0.id, $0.frame) })
        #expect(vertFrames["w-a"] == LayoutFrame(x: 0, y: 0, w: 6, h: 2))
        #expect(vertFrames["w-b"] == LayoutFrame(x: 0, y: 2, w: 6, h: 2))
        #expect(vertFrames["w-c"] == LayoutFrame(x: 0, y: 4, w: 12, h: 2))
        // Idempotent
        #expect(LayoutEngine.packScreen(packedVert) == packedVert)

        // Packing `.none` still prevents overlaps, but preserves intentional vertical gaps.
        let freeScreen = LayoutScreen(
            id: "s-free",
            name: "Free",
            grid: LayoutGridConfig(columns: 12, packing: .none, rowUnit: .standard),
            widgets: widgets
        )
        let packedFree = LayoutEngine.packScreen(freeScreen, pinnedWidgetIds: ["w-b"])
        let freeFrames = Dictionary(uniqueKeysWithValues: packedFree.widgets.map { ($0.id, $0.frame) })
        #expect(freeFrames["w-b"] == LayoutFrame(x: 0, y: 0, w: 6, h: 2))
        #expect(freeFrames["w-a"] == LayoutFrame(x: 0, y: 2, w: 6, h: 2))
        #expect(freeFrames["w-c"] == LayoutFrame(x: 0, y: 6, w: 12, h: 2))
    }

    @Test func responsivePackingRespectsMinimumSizesAndNeverOverlaps() throws {
        let doc = try LayoutCodec.decode(loadFixtureData("multi-profile-studio.json"))
        let command = try #require(doc.profiles[0].screens.first { $0.id == "screen-command" })

        for cols in [12, 8, 6, 4, 2, 1] {
            let result = LayoutEngine.resolveResponsiveLayout(screen: command, columns: cols)
            #expect(result.columns == cols)
            #expect(result.hiddenWidgetIds == ["w-shelf-preview-hidden"])
            #expect(result.placements.count == command.widgets.filter { !$0.hidden }.count)

            for placement in result.placements {
                let widget = try #require(command.widgets.first { $0.id == placement.widgetId })
                let constraints = LayoutEngine.effectiveConstraints(for: widget)
                #expect(placement.frame.x >= 0)
                #expect(placement.frame.y >= 0)
                #expect(placement.frame.right <= cols)
                #expect(placement.frame.w >= min(constraints.minW, cols))
                #expect(placement.frame.h >= constraints.minH)
            }
            for i in 0..<result.placements.count {
                for j in (i + 1)..<result.placements.count {
                    #expect(!result.placements[i].frame.intersects(result.placements[j].frame))
                }
            }
        }
    }

    // MARK: - Widget, Group, Transfer, Screen & Profile Operations

    @Test func widgetLifecycleMoveResizeDuplicateHideShowAndLock() throws {
        var doc = LegacyLayoutConverter.defaultDocument(platform: .macos)

        // Add custom proxy widget with autoPlace.
        let proxyWidget = LayoutWidget(
            id: "w-proxy-1",
            kind: .proxyStatus,
            title: "Proxy",
            source: LayoutSourceRef(domain: .proxy, targetId: "local-proxy", scope: "health"),
            frame: LayoutFrame(x: 0, y: 0, w: 6, h: 2),
            constraints: LayoutSizeConstraints(minW: 4, minH: 2, maxW: 8, maxH: 4)
        )
        doc = try LayoutEngine.addWidget(
            to: doc,
            profileId: "profile-default",
            screenId: "screen-dashboard",
            widget: proxyWidget,
            autoPlace: true
        )
        let added = try #require(doc.profiles[0].screens[0].widgets.first { $0.id == "w-proxy-1" })
        #expect(added.frame == LayoutFrame(x: 0, y: 6, w: 6, h: 2))

        // Resize clamps to custom constraints (min 4x2, max 8x4).
        doc = try LayoutEngine.resizeWidget(
            in: doc,
            profileId: "profile-default",
            screenId: "screen-dashboard",
            widgetId: "w-proxy-1",
            w: 12,
            h: 1
        )
        let resized = try #require(doc.profiles[0].screens[0].widgets.first { $0.id == "w-proxy-1" })
        #expect(resized.frame.w == 8)
        #expect(resized.frame.h == 2)

        // Duplicate gets independent stable ID and identical opaque source.
        let dup = try LayoutEngine.duplicateWidget(
            in: doc,
            profileId: "profile-default",
            screenId: "screen-dashboard",
            widgetId: "w-proxy-1"
        )
        doc = dup.document
        #expect(dup.duplicatedWidgetId == "w-proxy-1-copy")
        let copy = try #require(doc.profiles[0].screens[0].widgets.first { $0.id == dup.duplicatedWidgetId })
        #expect(copy.id != "w-proxy-1")
        #expect(copy.source == proxyWidget.source)
        #expect(LayoutEngine.validate(doc).isEmpty)

        // Lock rejects move and resize.
        doc = try LayoutEngine.updateWidget(
            in: doc,
            profileId: "profile-default",
            screenId: "screen-dashboard",
            widgetId: "w-proxy-1"
        ) { $0.locked = true }

        #expect(throws: LayoutError.widgetLocked("w-proxy-1")) {
            try LayoutEngine.moveWidget(
                in: doc,
                profileId: "profile-default",
                screenId: "screen-dashboard",
                widgetId: "w-proxy-1",
                x: 2,
                y: 0
            )
        }
        #expect(throws: LayoutError.widgetLocked("w-proxy-1")) {
            try LayoutEngine.resizeWidget(
                in: doc,
                profileId: "profile-default",
                screenId: "screen-dashboard",
                widgetId: "w-proxy-1",
                w: 6,
                h: 2
            )
        }

        // Hide remembers frame, closes gap; show restores cleanly.
        let beforeHide = try #require(doc.profiles[0].screens[0].widgets.first { $0.id == "w-dashboard-provider-claude" }).frame
        doc = try LayoutEngine.setWidgetHidden(
            in: doc,
            profileId: "profile-default",
            screenId: "screen-dashboard",
            widgetId: "w-dashboard-provider-claude",
            hidden: true
        )
        let hiddenWidget = try #require(doc.profiles[0].screens[0].widgets.first { $0.id == "w-dashboard-provider-claude" })
        #expect(hiddenWidget.hidden)
        #expect(hiddenWidget.frame == beforeHide)

        doc = try LayoutEngine.setWidgetHidden(
            in: doc,
            profileId: "profile-default",
            screenId: "screen-dashboard",
            widgetId: "w-dashboard-provider-claude",
            hidden: false
        )
        let restored = try #require(doc.profiles[0].screens[0].widgets.first { $0.id == "w-dashboard-provider-claude" })
        #expect(!restored.hidden)
        #expect(restored.frame == beforeHide)
        #expect(LayoutEngine.validate(doc).isEmpty)
    }

    @Test func groupOperationsAndCohesiveMove() throws {
        var doc = LegacyLayoutConverter.defaultDocument(platform: .macos)

        let grouped = try LayoutEngine.groupWidgets(
            in: doc,
            profileId: "profile-default",
            screenId: "screen-system",
            widgetIds: ["w-system-cpu", "w-system-memory"],
            name: "Compute",
            groupId: "g-compute",
            themeRef: LayoutThemeReference(surfaceToken: "neutral")
        )
        doc = grouped.document
        #expect(grouped.groupId == "g-compute")

        // Move group right by +4: CPU (0..4) + Memory (4..8) shift to (4..8) and (8..12), pushing Disk down.
        doc = try LayoutEngine.moveGroup(
            in: doc,
            profileId: "profile-default",
            screenId: "screen-system",
            groupId: "g-compute",
            deltaX: 6, // clamps to +4 so bounding box stays <= 12
            deltaY: 0
        )
        let systemScreen = try #require(doc.profiles[0].screens.first { $0.id == "screen-system" })
        let frames = Dictionary(uniqueKeysWithValues: systemScreen.widgets.map { ($0.id, $0.frame) })
        #expect(frames["w-system-cpu"] == LayoutFrame(x: 4, y: 0, w: 4, h: 2))
        #expect(frames["w-system-memory"] == LayoutFrame(x: 8, y: 0, w: 4, h: 2))
        #expect(frames["w-system-disk"] == LayoutFrame(x: 8, y: 2, w: 4, h: 2))

        // Moving widget into another group detaches from old group (partition invariant).
        let secondGroup = try LayoutEngine.groupWidgets(
            in: doc,
            profileId: "profile-default",
            screenId: "screen-system",
            widgetIds: ["w-system-memory", "w-system-disk"],
            name: "Storage & RAM",
            groupId: "g-storage"
        )
        doc = secondGroup.document
        let screenAfter = try #require(doc.profiles[0].screens.first { $0.id == "screen-system" })
        #expect(screenAfter.groups.first { $0.id == "g-compute" }?.widgetIds == ["w-system-cpu"])
        #expect(screenAfter.groups.first { $0.id == "g-storage" }?.widgetIds == ["w-system-memory", "w-system-disk"])

        // Removing the sole remaining widget from g-compute prunes the empty group.
        doc = try LayoutEngine.removeWidgetsFromGroup(
            in: doc,
            profileId: "profile-default",
            screenId: "screen-system",
            groupId: "g-compute",
            widgetIds: ["w-system-cpu"]
        )
        let pruned = try #require(doc.profiles[0].screens.first { $0.id == "screen-system" })
        #expect(pruned.groups.map(\.id) == ["g-storage"])

        // Collapse and ungroup.
        doc = try LayoutEngine.updateGroup(
            in: doc,
            profileId: "profile-default",
            screenId: "screen-system",
            groupId: "g-storage",
            name: "RAM + Disk",
            collapsed: true
        )
        let collapsed = try #require(doc.profiles[0].screens.first { $0.id == "screen-system" }?.groups.first)
        #expect(collapsed.name == "RAM + Disk")
        #expect(collapsed.collapsed)

        doc = try LayoutEngine.ungroup(
            in: doc,
            profileId: "profile-default",
            screenId: "screen-system",
            groupId: "g-storage"
        )
        #expect(doc.profiles[0].screens.first { $0.id == "screen-system" }?.groups.isEmpty == true)
        #expect(LayoutEngine.validate(doc).isEmpty)
    }

    @Test func transferAcrossProfilesAndShelfProtection() throws {
        var doc = try LayoutCodec.decode(loadFixtureData("multi-profile-studio.json"))

        // Reject transferring onto Shelf screen.
        #expect(throws: LayoutError.incompatibleScreenKind(screenId: "screen-shelf", expected: .grid, actual: .shelf)) {
            try LayoutEngine.transferWidget(
                in: doc,
                widgetId: "w-provider-claude",
                fromProfileId: "profile-studio",
                fromScreenId: "screen-command",
                toProfileId: "profile-studio",
                toScreenId: "screen-shelf"
            )
        }

        // Transfer across profiles preserves independent stable ID and detaches from source group.
        doc = try LayoutEngine.transferWidget(
            in: doc,
            widgetId: "w-acct-alpha",
            fromProfileId: "profile-studio",
            fromScreenId: "screen-command",
            toProfileId: "profile-focus",
            toScreenId: "screen-focus",
            targetPosition: (x: 0, y: 2)
        )
        let src = try #require(doc.profiles.first { $0.id == "profile-studio" }?.screens.first { $0.id == "screen-command" })
        let dst = try #require(doc.profiles.first { $0.id == "profile-focus" }?.screens.first { $0.id == "screen-focus" })
        #expect(!src.widgets.contains { $0.id == "w-acct-alpha" })
        #expect(src.groups.first { $0.id == "group-accounts" }?.widgetIds == ["w-acct-alpha-dup", "w-grp-core"])
        let transferred = try #require(dst.widgets.first { $0.id == "w-acct-alpha" })
        #expect(transferred.frame == LayoutFrame(x: 0, y: 2, w: 6, h: 2))
        #expect(LayoutEngine.validate(doc).isEmpty)
    }

    @Test func customScreensProfilesAndShelfSemantics() throws {
        var doc = LegacyLayoutConverter.defaultDocument(platform: .macos)

        // Add named custom screen and activate.
        let customScreen = LayoutScreen(
            id: "screen-ops",
            name: "Ops & Proxy",
            kind: .grid,
            builtInRole: nil,
            icon: "network",
            themeRef: LayoutThemeReference(themeId: "circuit", appearance: .dark)
        )
        doc = try LayoutEngine.addScreen(to: doc, profileId: "profile-default", screen: customScreen, activate: true)
        #expect(doc.profiles[0].activeScreenId == "screen-ops")

        // Reorder screens.
        doc = try LayoutEngine.reorderScreens(
            in: doc,
            profileId: "profile-default",
            screenIds: ["screen-ops", "screen-shelf"]
        )
        #expect(doc.profiles[0].screens.map(\.id) == [
            "screen-ops", "screen-shelf", "screen-dashboard", "screen-usage", "screen-system"
        ])

        // Update Shelf semantics and clamp invalid values.
        doc = try LayoutEngine.updateShelfSemantics(
            in: doc,
            profileId: "profile-default",
            screenId: "screen-shelf"
        ) { shelf in
            shelf.expanded = true
            shelf.compactColumns = 3
            shelf.expandedColumns = 2 // clamped up to compactColumns
            shelf.retentionDays = -5 // clamped to 0
        }
        let shelf = try #require(doc.profiles[0].screens.first { $0.id == "screen-shelf" }?.shelf)
        #expect(shelf.expanded)
        #expect(shelf.compactColumns == 3)
        #expect(shelf.expandedColumns == 3)
        #expect(shelf.retentionDays == 0)

        // Duplicate profile keeps Shelf semantics and assigns globally unique widget IDs.
        let dupProfile = try LayoutEngine.duplicateProfile(
            in: doc,
            profileId: "profile-default",
            newName: "Work",
            newProfileId: "profile-work",
            activate: true
        )
        doc = dupProfile.document
        #expect(doc.activeProfileId == "profile-work")
        let workShelf = try #require(doc.profiles.first { $0.id == "profile-work" }?.screens.first { $0.id == "screen-shelf" }?.shelf)
        #expect(workShelf == shelf)
        #expect(LayoutEngine.validate(doc).isEmpty)

        // Remove profile switches activeProfileId cleanly.
        doc = try LayoutEngine.removeProfile(from: doc, profileId: "profile-work")
        #expect(doc.activeProfileId == "profile-default")
        #expect(throws: LayoutError.emptyProfiles) {
            try LayoutEngine.removeProfile(from: doc, profileId: "profile-default")
        }
    }

    // MARK: - Undo, Redo & Reset

    @Test func historySupportsUndoRedoResetAndUndoAfterReset() throws {
        let initial = LegacyLayoutConverter.defaultDocument(platform: .macos)
        var history = LayoutHistory(document: initial, maxDepth: 3)
        #expect(!history.canUndo)
        #expect(!history.canRedo)

        // No-op does not push undo entry.
        try history.perform { $0 }
        #expect(!history.canUndo)

        try history.perform { doc in
            try LayoutEngine.renameProfile(in: doc, profileId: "profile-default", name: "Step 1")
        }
        try history.perform { doc in
            try LayoutEngine.renameProfile(in: doc, profileId: "profile-default", name: "Step 2")
        }
        try history.perform { doc in
            try LayoutEngine.renameProfile(in: doc, profileId: "profile-default", name: "Step 3")
        }
        try history.perform { doc in
            try LayoutEngine.renameProfile(in: doc, profileId: "profile-default", name: "Step 4")
        }

        // maxDepth = 3 trims oldest state.
        #expect(history.undoStack.count == 3)
        #expect(history.current.profiles[0].name == "Step 4")

        let didUndo1 = history.undo()
        #expect(didUndo1)
        #expect(history.current.profiles[0].name == "Step 3")
        #expect(history.canRedo)

        let didRedo1 = history.redo()
        #expect(didRedo1)
        #expect(history.current.profiles[0].name == "Step 4")
        #expect(!history.canRedo)

        // Reset to baseline is itself undoable!
        let didReset = history.resetToBaseline()
        #expect(didReset)
        #expect(history.current == initial)
        #expect(history.canUndo)

        let didUndoReset = history.undo()
        #expect(didUndoReset)
        #expect(history.current.profiles[0].name == "Step 4")

        // Reset single screen to baseline counterpart.
        try history.perform { doc in
            try LayoutEngine.setWidgetHidden(
                in: doc,
                profileId: "profile-default",
                screenId: "screen-dashboard",
                widgetId: "w-dashboard-provider-claude",
                hidden: true
            )
        }
        try history.resetScreen(profileId: "profile-default", screenId: "screen-dashboard")
        let claude = try #require(history.current.profiles[0].screens[0].widgets.first { $0.id == "w-dashboard-provider-claude" })
        #expect(!claude.hidden)
    }

    // MARK: - Normalization Repairs

    @Test func normalizeRepairsCorruptDocumentToValidState() {
        let broken = LayoutDocument(
            schemaVersion: 99,
            documentId: "   ",
            activeProfileId: "missing-profile",
            profiles: [
                LayoutProfile(
                    id: "p1",
                    name: "Broken",
                    activeScreenId: "missing-screen",
                    screens: [
                        LayoutScreen(
                            id: "s1",
                            name: "Grid",
                            kind: .grid,
                            grid: LayoutGridConfig(columns: 4, packing: .vertical, rowUnit: .standard),
                            widgets: [
                                LayoutWidget(
                                    id: "dup",
                                    kind: .providerTile,
                                    source: LayoutSourceRef(domain: .provider, targetId: "claude"),
                                    frame: LayoutFrame(x: -5, y: -2, w: 1, h: 0)
                                ),
                                LayoutWidget(
                                    id: "dup",
                                    kind: .providerTile,
                                    source: LayoutSourceRef(domain: .provider, targetId: "codex"),
                                    frame: LayoutFrame(x: 0, y: 0, w: 20, h: 2)
                                ),
                            ],
                            groups: [
                                LayoutWidgetGroup(id: "g1", name: "G", widgetIds: ["dup", "ghost", "dup"]),
                                LayoutWidgetGroup(id: "g2", name: "Empty", widgetIds: ["ghost"]),
                            ]
                        ),
                        LayoutScreen(
                            id: "s-shelf",
                            name: "Shelf",
                            kind: .shelf,
                            widgets: [
                                LayoutWidget(
                                    id: "stray",
                                    kind: .custom,
                                    source: LayoutSourceRef(domain: .tools, targetId: "x"),
                                    frame: LayoutFrame(x: 0, y: 0, w: 4, h: 2)
                                )
                            ],
                            shelf: nil
                        ),
                    ]
                )
            ]
        )

        #expect(!LayoutEngine.validate(broken).isEmpty)
        let repaired = LayoutEngine.normalize(broken)
        #expect(LayoutEngine.validate(repaired).isEmpty)
        #expect(repaired.schemaVersion == LayoutSchema.currentVersion)
        #expect(repaired.activeProfileId == "p1")
        #expect(repaired.profiles[0].activeScreenId == "s1")
        #expect(repaired.profiles[0].screens[1].widgets.isEmpty)
        #expect(repaired.profiles[0].screens[1].shelf == .standard)

        // Empty profiles fallback is canonical and valid.
        let emptyRepaired = LayoutEngine.normalize(LayoutDocument(
            schemaVersion: 1,
            documentId: "empty-doc",
            activeProfileId: "none",
            profiles: []
        ))
        #expect(LayoutEngine.validate(emptyRepaired).isEmpty)
        #expect(emptyRepaired.documentId == "empty-doc")
        #expect(emptyRepaired.profiles.count == 1)
        #expect(emptyRepaired.profiles[0].activeScreenId == "screen-main")
    }

    @Test func duplicateScreenRemapsIdsAndLegacyOddDashboardSpansFullWidth() throws {
        let legacy = LegacyLayoutConverter.convert(LegacyLayoutSnapshot(
            platform: .macos,
            providerOrder: ["claude", "codex", "cursor"],
            connectedProviders: ["claude", "codex", "cursor"],
            panelLayout: "grid"
        ))
        let dash = try #require(legacy.profiles[0].screens.first { $0.id == "screen-dashboard" })
        let cursorTile = try #require(dash.widgets.first { $0.id == "w-dashboard-provider-cursor" })
        #expect(cursorTile.frame == LayoutFrame(x: 0, y: 2, w: 12, h: 2))

        // Duplicate screen clears builtInRole and creates independent stable widget IDs.
        let dup = try LayoutEngine.duplicateScreen(
            in: legacy,
            profileId: "profile-default",
            screenId: "screen-dashboard",
            newName: "Dashboard Alt",
            activate: true
        )
        let alt = try #require(dup.document.profiles[0].screens.first { $0.id == dup.screenId })
        #expect(alt.builtInRole == nil)
        #expect(alt.name == "Dashboard Alt")
        #expect(Set(alt.widgets.map(\.id)).isDisjoint(with: Set(dash.widgets.map(\.id))))
        #expect(LayoutEngine.validate(dup.document).isEmpty)
    }

    // MARK: - Shared Cross-Platform Equivalence Scenarios

    private struct EquivalenceSuite: Decodable {
        struct ResponsiveCase: Decodable {
            let name: String
            let fixture: String
            let profileId: String
            let screenId: String
            let columns: Int
            let expectedTotalRows: Int
            let expectedHiddenWidgetIds: [String]
            let expectedPlacements: [LayoutPlacement]
        }

        struct LegacyCase: Decodable {
            let name: String
            let snapshot: LegacyLayoutSnapshot
            let expectedActiveScreenId: String
            let expectedProfileThemeId: String?
            let expectedShelfExpanded: Bool
            let expectedShelfRetentionDays: Int
            let expectedDashboardVisibleOrder: [String]?
            let expectedUsageVisibleFrames: [LayoutPlacement]
        }

        struct MutationStep: Decodable {
            let op: String
            let screenId: String?
            let fromScreenId: String?
            let toScreenId: String?
            let widgetId: String?
            let newWidgetId: String?
            let x: Int?
            let y: Int?
            let w: Int?
            let h: Int?
            let groupId: String?
            let name: String?
            let widgetIds: [String]?
        }

        struct MutationScript: Decodable {
            let fixture: String
            let profileId: String
            let steps: [MutationStep]
            let expectedDashboardFrames: [LayoutPlacement]
            let expectedSystemFrames: [LayoutPlacement]
            let expectedDashboardGroupMembers: [String]
        }

        let responsiveCases: [ResponsiveCase]
        let legacyCases: [LegacyCase]
        let mutationScript: MutationScript
    }

    @Test func sharedEquivalenceScenariosMatchExactly() throws {
        let suite = try JSONDecoder().decode(EquivalenceSuite.self, from: loadFixtureData("equivalence-scenarios.json"))

        for scenario in suite.responsiveCases {
            let doc = try LayoutCodec.decode(loadFixtureData(scenario.fixture))
            let profile = try #require(doc.profiles.first { $0.id == scenario.profileId })
            let screen = try #require(profile.screens.first { $0.id == scenario.screenId })
            let result = LayoutEngine.resolveResponsiveLayout(screen: screen, columns: scenario.columns)
            #expect(result.totalRows == scenario.expectedTotalRows, "\(scenario.name) totalRows")
            #expect(result.hiddenWidgetIds == scenario.expectedHiddenWidgetIds, "\(scenario.name) hiddenWidgetIds")
            #expect(result.placements == scenario.expectedPlacements, "\(scenario.name) placements")
        }

        for scenario in suite.legacyCases {
            let doc = LegacyLayoutConverter.convert(scenario.snapshot)
            #expect(LayoutEngine.validate(doc).isEmpty, "\(scenario.name) validation")
            let profile = doc.profiles[0]
            #expect(profile.activeScreenId == scenario.expectedActiveScreenId, "\(scenario.name) activeScreen")
            #expect(profile.themeRef?.themeId == scenario.expectedProfileThemeId, "\(scenario.name) themeId")

            let shelf = try #require(profile.screens.first { $0.kind == .shelf }?.shelf)
            #expect(shelf.expanded == scenario.expectedShelfExpanded, "\(scenario.name) shelfExpanded")
            #expect(shelf.retentionDays == scenario.expectedShelfRetentionDays, "\(scenario.name) shelfRetention")

            if let expectedDash = scenario.expectedDashboardVisibleOrder {
                let dash = try #require(profile.screens.first { $0.id == "screen-dashboard" })
                let visibleIds = LayoutEngine.visibleWidgetsInReadingOrder(on: dash).map(\.id)
                #expect(visibleIds == expectedDash, "\(scenario.name) dashboard visible order")
            } else {
                #expect(profile.screens.first { $0.id == "screen-dashboard" } == nil)
            }

            let usage = try #require(profile.screens.first { $0.id == "screen-usage" })
            let usagePlacements = LayoutEngine.visibleWidgetsInReadingOrder(on: usage).map {
                LayoutPlacement(widgetId: $0.id, frame: $0.frame)
            }
            #expect(usagePlacements == scenario.expectedUsageVisibleFrames, "\(scenario.name) usage frames")
        }

        let script = suite.mutationScript
        var doc = try LayoutCodec.decode(loadFixtureData(script.fixture))
        for step in script.steps {
            switch step.op {
            case "move":
                doc = try LayoutEngine.moveWidget(
                    in: doc,
                    profileId: script.profileId,
                    screenId: try #require(step.screenId),
                    widgetId: try #require(step.widgetId),
                    x: try #require(step.x),
                    y: try #require(step.y)
                )
            case "resize":
                doc = try LayoutEngine.resizeWidget(
                    in: doc,
                    profileId: script.profileId,
                    screenId: try #require(step.screenId),
                    widgetId: try #require(step.widgetId),
                    w: try #require(step.w),
                    h: try #require(step.h)
                )
            case "duplicate":
                doc = try LayoutEngine.duplicateWidget(
                    in: doc,
                    profileId: script.profileId,
                    screenId: try #require(step.screenId),
                    widgetId: try #require(step.widgetId),
                    newWidgetId: step.newWidgetId
                ).document
            case "hide":
                doc = try LayoutEngine.setWidgetHidden(
                    in: doc,
                    profileId: script.profileId,
                    screenId: try #require(step.screenId),
                    widgetId: try #require(step.widgetId),
                    hidden: true
                )
            case "show":
                doc = try LayoutEngine.setWidgetHidden(
                    in: doc,
                    profileId: script.profileId,
                    screenId: try #require(step.screenId),
                    widgetId: try #require(step.widgetId),
                    hidden: false
                )
            case "group":
                doc = try LayoutEngine.groupWidgets(
                    in: doc,
                    profileId: script.profileId,
                    screenId: try #require(step.screenId),
                    widgetIds: try #require(step.widgetIds),
                    name: try #require(step.name),
                    groupId: step.groupId
                ).document
            case "transfer":
                doc = try LayoutEngine.transferWidget(
                    in: doc,
                    widgetId: try #require(step.widgetId),
                    fromProfileId: script.profileId,
                    fromScreenId: try #require(step.fromScreenId),
                    toProfileId: script.profileId,
                    toScreenId: try #require(step.toScreenId)
                )
            default:
                Issue.record("Unknown mutation op: \(step.op)")
            }
        }

        #expect(LayoutEngine.validate(doc).isEmpty)
        let profile = try #require(doc.profiles.first { $0.id == script.profileId })
        let dash = try #require(profile.screens.first { $0.id == "screen-dashboard" })
        let sys = try #require(profile.screens.first { $0.id == "screen-system" })

        #expect(LayoutEngine.visibleWidgetsInReadingOrder(on: dash).map {
            LayoutPlacement(widgetId: $0.id, frame: $0.frame)
        } == script.expectedDashboardFrames)
        #expect(LayoutEngine.visibleWidgetsInReadingOrder(on: sys).map {
            LayoutPlacement(widgetId: $0.id, frame: $0.frame)
        } == script.expectedSystemFrames)
        #expect(dash.groups.first { $0.id == "group-codex-pair" }?.widgetIds == script.expectedDashboardGroupMembers)
    }
}
