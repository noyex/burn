import Foundation

/// Target platform preset for legacy layout conversion and default Burn 2.0 documents.
enum LegacyLayoutPlatform: String, Codable, CaseIterable, Hashable, Sendable {
    case macos
    case windows
}

/// Portable snapshot of Burn 1.x layout settings from either macOS (`Settings.swift`) or Windows (`types.ts`).
struct LegacyLayoutSnapshot: Codable, Equatable, Hashable, Sendable {
    var platform: LegacyLayoutPlatform
    var providerOrder: [String]
    var connectedProviders: [String]?
    var panelHidden: [String]
    var dashboardHiddenStats: [String]
    var panelLayout: String
    var panelOrder: String
    var cardSizes: [String: String]
    var cardColors: [String: String]
    var cardWindows: [String: String]
    var hiddenCardWindows: [String: [String]]
    var showsSpending: Bool
    var shelfExpanded: Bool
    var shelfRetentionDays: Int
    var activeTab: String
    var selectedThemeId: String?

    init(
        platform: LegacyLayoutPlatform = .macos,
        providerOrder: [String] = ["claude", "codex", "cursor", "antigravity"],
        connectedProviders: [String]? = nil,
        panelHidden: [String] = [],
        dashboardHiddenStats: [String] = [],
        panelLayout: String = "custom",
        panelOrder: String = "manual",
        cardSizes: [String: String] = [:],
        cardColors: [String: String] = [:],
        cardWindows: [String: String] = [:],
        hiddenCardWindows: [String: [String]] = [:],
        showsSpending: Bool = true,
        shelfExpanded: Bool = false,
        shelfRetentionDays: Int = 7,
        activeTab: String? = nil,
        selectedThemeId: String? = nil
    ) {
        self.platform = platform
        self.providerOrder = providerOrder
        self.connectedProviders = connectedProviders
        self.panelHidden = panelHidden
        self.dashboardHiddenStats = dashboardHiddenStats
        self.panelLayout = panelLayout
        self.panelOrder = panelOrder
        self.cardSizes = cardSizes
        self.cardColors = cardColors
        self.cardWindows = cardWindows
        self.hiddenCardWindows = hiddenCardWindows
        self.showsSpending = showsSpending
        self.shelfExpanded = shelfExpanded
        self.shelfRetentionDays = shelfRetentionDays
        self.activeTab = activeTab ?? (platform == .macos ? "dashboard" : "usage")
        self.selectedThemeId = selectedThemeId
    }
}

/// Converts current Burn 1.x settings and default layouts into a portable v1 `LayoutDocument`.
enum LegacyLayoutConverter {
    static let knownProviders: [String] = ["claude", "codex", "cursor", "antigravity"]
    static let knownStats: [String] = ["cpu", "memory", "disk"]

    static func defaultDocument(platform: LegacyLayoutPlatform = .macos) -> LayoutDocument {
        convert(LegacyLayoutSnapshot(platform: platform))
    }

    /// Captures a `LegacyLayoutSnapshot` from the live macOS `Settings` instance without modifying `Settings.swift`.
    @MainActor
    static func snapshot(
        from settings: Settings,
        connectedProviders: [ProviderID]? = nil,
        selectedThemeId: String? = nil
    ) -> LegacyLayoutSnapshot {
        var sizes: [String: String] = [:]
        var colors: [String: String] = [:]
        var windows: [String: String] = [:]
        var hiddenWindows: [String: [String]] = [:]
        var hiddenProviders: [String] = []

        for provider in ProviderID.allCases {
            sizes[provider.rawValue] = settings.customSize(provider).rawValue
            colors[provider.rawValue] = settings.cardColor(provider).rawValue
            windows[provider.rawValue] = settings.cardWindow(provider)
            let hidden = settings.hiddenCardWindows(provider).sorted()
            if !hidden.isEmpty { hiddenWindows[provider.rawValue] = hidden }
            if !settings.showsOnDashboard(provider) { hiddenProviders.append(provider.rawValue) }
        }

        let hiddenStats = DashboardStat.allCases
            .filter { !settings.showsOnDashboard($0) }
            .map(\.rawValue)

        return LegacyLayoutSnapshot(
            platform: .macos,
            providerOrder: settings.providerOrder.map(\.rawValue),
            connectedProviders: connectedProviders?.map(\.rawValue),
            panelHidden: hiddenProviders,
            dashboardHiddenStats: hiddenStats,
            panelLayout: settings.panelLayout.rawValue,
            panelOrder: settings.panelOrder.rawValue,
            cardSizes: sizes,
            cardColors: colors,
            cardWindows: windows,
            hiddenCardWindows: hiddenWindows,
            showsSpending: true,
            shelfExpanded: settings.shelfExpanded,
            shelfRetentionDays: settings.shelfRetentionDays,
            activeTab: settings.tab.rawValue,
            selectedThemeId: selectedThemeId
        )
    }

    static func convert(_ snapshot: LegacyLayoutSnapshot) -> LayoutDocument {
        let orderedProviders = repairProviderOrder(snapshot.providerOrder)
        let activeProviders: [String]
        if let connected = snapshot.connectedProviders {
            let connectedSet = Set(connected)
            activeProviders = orderedProviders.filter { connectedSet.contains($0) }
        } else {
            activeProviders = orderedProviders
        }

        let hiddenSet = Set(snapshot.panelHidden)
        let visibleProviders = activeProviders.filter { !hiddenSet.contains($0) }
        let hiddenProviders = activeProviders.filter { hiddenSet.contains($0) }

        var screens: [LayoutScreen] = []

        if snapshot.platform == .macos {
            screens.append(buildDashboardScreen(
                visibleProviders: visibleProviders,
                hiddenProviders: hiddenProviders,
                snapshot: snapshot
            ))
        }

        screens.append(buildUsageScreen(
            visibleProviders: visibleProviders,
            hiddenProviders: hiddenProviders,
            snapshot: snapshot
        ))

        if snapshot.platform == .macos {
            screens.append(buildSystemScreen())
        }

        screens.append(buildShelfScreen(snapshot: snapshot))

        let targetScreenId = screenId(forLegacyTab: snapshot.activeTab, available: screens)
        let profileTheme = snapshot.selectedThemeId.flatMap { id -> LayoutThemeReference? in
            let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : LayoutThemeReference(themeId: trimmed)
        }

        let profile = LayoutProfile(
            id: "profile-default",
            name: "Default",
            activeScreenId: targetScreenId,
            themeRef: profileTheme,
            screens: screens
        )

        return LayoutEngine.normalize(LayoutDocument(
            schemaVersion: LayoutSchema.currentVersion,
            documentId: "layout-\(snapshot.platform.rawValue)-default",
            activeProfileId: profile.id,
            profiles: [profile]
        ))
    }

    // MARK: - Screen Builders

    private static func buildDashboardScreen(
        visibleProviders: [String],
        hiddenProviders: [String],
        snapshot: LegacyLayoutSnapshot
    ) -> LayoutScreen {
        var widgets: [LayoutWidget] = []
        var cursorY = 0

        // Matches `DashboardView.rows`: two tiles per row; an odd trailing tile spans full width.
        var idx = 0
        while idx < visibleProviders.count {
            let remainingCount = visibleProviders.count - idx
            if remainingCount == 1 {
                let provider = visibleProviders[idx]
                widgets.append(makeProviderWidget(
                    id: "w-dashboard-provider-\(provider)",
                    kind: .providerTile,
                    provider: provider,
                    frame: LayoutFrame(x: 0, y: cursorY, w: 12, h: 2),
                    hidden: false,
                    legacySize: nil,
                    snapshot: snapshot
                ))
                cursorY += 2
                idx += 1
            } else {
                let left = visibleProviders[idx]
                let right = visibleProviders[idx + 1]
                widgets.append(makeProviderWidget(
                    id: "w-dashboard-provider-\(left)",
                    kind: .providerTile,
                    provider: left,
                    frame: LayoutFrame(x: 0, y: cursorY, w: 6, h: 2),
                    hidden: false,
                    legacySize: nil,
                    snapshot: snapshot
                ))
                widgets.append(makeProviderWidget(
                    id: "w-dashboard-provider-\(right)",
                    kind: .providerTile,
                    provider: right,
                    frame: LayoutFrame(x: 6, y: cursorY, w: 6, h: 2),
                    hidden: false,
                    legacySize: nil,
                    snapshot: snapshot
                ))
                cursorY += 2
                idx += 2
            }
        }

        let hiddenStatsSet = Set(snapshot.dashboardHiddenStats)
        let visibleStats = knownStats.filter { !hiddenStatsSet.contains($0) }
        widgets.append(LayoutWidget(
            id: "w-dashboard-system",
            kind: .resourceOverview,
            title: "System",
            source: LayoutSourceRef(
                domain: .system,
                targetId: "overview",
                scope: visibleStats.isEmpty ? nil : visibleStats.joined(separator: ",")
            ),
            frame: LayoutFrame(x: 0, y: cursorY, w: 12, h: 2),
            hidden: visibleStats.isEmpty,
            options: visibleStats.isEmpty ? nil : ["stats": .stringList(visibleStats)]
        ))
        if !visibleStats.isEmpty { cursorY += 2 }

        // Preserve hidden providers so unhiding restores their tile settings.
        var hiddenY = cursorY
        for (offset, provider) in hiddenProviders.enumerated() {
            let col = (offset % 2) * 6
            widgets.append(makeProviderWidget(
                id: "w-dashboard-provider-\(provider)",
                kind: .providerTile,
                provider: provider,
                frame: LayoutFrame(x: col, y: hiddenY, w: 6, h: 2),
                hidden: true,
                legacySize: nil,
                snapshot: snapshot
            ))
            if offset % 2 == 1 { hiddenY += 2 }
        }

        return LayoutScreen(
            id: "screen-dashboard",
            name: "Dashboard",
            kind: .grid,
            builtInRole: .dashboard,
            icon: "square.grid.2x2",
            grid: LayoutGridConfig(columns: LayoutSchema.gridColumns, packing: .vertical, rowUnit: .standard),
            widgets: widgets
        )
    }

    private static func buildUsageScreen(
        visibleProviders: [String],
        hiddenProviders: [String],
        snapshot: LegacyLayoutSnapshot
    ) -> LayoutScreen {
        let sizeMap = resolveLegacySizes(
            layout: snapshot.panelLayout,
            cards: visibleProviders,
            savedCustomSizes: snapshot.cardSizes
        )

        // Matches `PanelArrangement.rows`: two consecutive M cards pair in one row.
        var rows: [[String]] = []
        for provider in visibleProviders {
            if sizeMap[provider] == "m",
               let last = rows.last,
               last.count == 1,
               sizeMap[last[0]] == "m" {
                rows[rows.count - 1].append(provider)
            } else {
                rows.append([provider])
            }
        }

        var widgets: [LayoutWidget] = []
        var cursorY = 0

        for row in rows {
            if row.count == 2 {
                let left = row[0]
                let right = row[1]
                widgets.append(makeProviderWidget(
                    id: "w-usage-provider-\(left)",
                    kind: .providerCard,
                    provider: left,
                    frame: LayoutFrame(x: 0, y: cursorY, w: 6, h: 2),
                    hidden: false,
                    legacySize: "m",
                    snapshot: snapshot
                ))
                widgets.append(makeProviderWidget(
                    id: "w-usage-provider-\(right)",
                    kind: .providerCard,
                    provider: right,
                    frame: LayoutFrame(x: 6, y: cursorY, w: 6, h: 2),
                    hidden: false,
                    legacySize: "m",
                    snapshot: snapshot
                ))
                cursorY += 2
            } else if let provider = row.first {
                let legacySize = sizeMap[provider] ?? "m"
                let dims = frameDimensions(forLegacyCardSize: legacySize)
                widgets.append(makeProviderWidget(
                    id: "w-usage-provider-\(provider)",
                    kind: .providerCard,
                    provider: provider,
                    frame: LayoutFrame(x: 0, y: cursorY, w: dims.w, h: dims.h),
                    hidden: false,
                    legacySize: legacySize,
                    snapshot: snapshot
                ))
                cursorY += dims.h
            }
        }

        widgets.append(LayoutWidget(
            id: "w-usage-spend",
            kind: .spendSummary,
            title: "Spend",
            source: LayoutSourceRef(domain: .spend, targetId: "summary", scope: "today"),
            frame: LayoutFrame(x: 0, y: cursorY, w: 12, h: 2),
            hidden: !snapshot.showsSpending
        ))
        if snapshot.showsSpending { cursorY += 2 }

        var hiddenY = cursorY
        for provider in hiddenProviders {
            let legacySize = customLegacySize(for: provider, saved: snapshot.cardSizes)
            let dims = frameDimensions(forLegacyCardSize: legacySize)
            widgets.append(makeProviderWidget(
                id: "w-usage-provider-\(provider)",
                kind: .providerCard,
                provider: provider,
                frame: LayoutFrame(x: 0, y: hiddenY, w: dims.w, h: dims.h),
                hidden: true,
                legacySize: legacySize,
                snapshot: snapshot
            ))
            hiddenY += dims.h
        }

        return LayoutScreen(
            id: "screen-usage",
            name: "Usage",
            kind: .grid,
            builtInRole: .usage,
            icon: "gauge.with.dots.needle.50percent",
            grid: LayoutGridConfig(columns: LayoutSchema.gridColumns, packing: .vertical, rowUnit: .standard),
            widgets: widgets
        )
    }

    private static func buildSystemScreen() -> LayoutScreen {
        LayoutScreen(
            id: "screen-system",
            name: "System",
            kind: .grid,
            builtInRole: .system,
            icon: "cpu",
            grid: LayoutGridConfig(columns: LayoutSchema.gridColumns, packing: .vertical, rowUnit: .standard),
            widgets: [
                LayoutWidget(
                    id: "w-system-cpu",
                    kind: .resourceMetric,
                    title: "CPU",
                    source: LayoutSourceRef(domain: .system, targetId: "cpu"),
                    frame: LayoutFrame(x: 0, y: 0, w: 4, h: 2)
                ),
                LayoutWidget(
                    id: "w-system-memory",
                    kind: .resourceMetric,
                    title: "Memory",
                    source: LayoutSourceRef(domain: .system, targetId: "memory"),
                    frame: LayoutFrame(x: 4, y: 0, w: 4, h: 2)
                ),
                LayoutWidget(
                    id: "w-system-disk",
                    kind: .resourceMetric,
                    title: "Disk",
                    source: LayoutSourceRef(domain: .system, targetId: "disk"),
                    frame: LayoutFrame(x: 8, y: 0, w: 4, h: 2)
                ),
            ]
        )
    }

    private static func buildShelfScreen(snapshot: LegacyLayoutSnapshot) -> LayoutScreen {
        LayoutScreen(
            id: "screen-shelf",
            name: "Shelf",
            kind: .shelf,
            builtInRole: .shelf,
            icon: "photo.stack",
            grid: LayoutGridConfig(columns: LayoutSchema.gridColumns, packing: .none, rowUnit: .standard),
            widgets: [],
            groups: [],
            shelf: LayoutEngine.normalizeShelf(ShelfSemantics(
                expanded: snapshot.shelfExpanded,
                compactColumns: 2,
                expandedColumns: 4,
                retentionDays: max(0, snapshot.shelfRetentionDays),
                captureEnabled: true,
                showFooterActions: true
            ))
        )
    }

    // MARK: - Legacy Mapping Helpers

    private static func makeProviderWidget(
        id: String,
        kind: LayoutWidgetKind,
        provider: String,
        frame: LayoutFrame,
        hidden: Bool,
        legacySize: String?,
        snapshot: LegacyLayoutSnapshot
    ) -> LayoutWidget {
        let windowId = snapshot.cardWindows[provider] ?? defaultWindow(for: provider)
        let surfaceToken = snapshot.cardColors[provider] ?? defaultBrandToken(for: provider)

        var options: [String: LayoutOptionValue] = [:]
        if let legacySize {
            options["legacySize"] = .string(legacySize)
        }
        if snapshot.panelOrder == "closestToLimit" {
            options["orderMode"] = .string("closestToLimit")
        }
        if let hiddenWins = snapshot.hiddenCardWindows[provider], !hiddenWins.isEmpty {
            options["hiddenWindows"] = .stringList(hiddenWins.sorted())
        }

        return LayoutWidget(
            id: id,
            kind: kind,
            title: providerDisplayName(provider),
            source: LayoutSourceRef(domain: .provider, targetId: provider, scope: windowId),
            frame: frame,
            hidden: hidden,
            themeRef: LayoutThemeReference(surfaceToken: surfaceToken),
            options: options.isEmpty ? nil : options
        )
    }

    private static func repairProviderOrder(_ saved: [String]) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        for entry in saved where knownProviders.contains(entry) && seen.insert(entry).inserted {
            result.append(entry)
        }
        for provider in knownProviders where seen.insert(provider).inserted {
            result.append(provider)
        }
        return result
    }

    private static func resolveLegacySizes(
        layout: String,
        cards: [String],
        savedCustomSizes: [String: String]
    ) -> [String: String] {
        var sizes: [String: String] = [:]
        for (index, provider) in cards.enumerated() {
            let size: String
            switch layout {
            case "grid":
                size = "m"
            case "list":
                size = "s"
            case "auto":
                size = cards.count == 1 ? "l" : cards.count == 2 ? "m" : index == 0 ? "l" : "s"
            default:
                size = customLegacySize(for: provider, saved: savedCustomSizes)
            }
            sizes[provider] = size
        }
        return sizes
    }

    private static func customLegacySize(for provider: String, saved: [String: String]) -> String {
        if let candidate = saved[provider], candidate == "s" || candidate == "m" || candidate == "l" {
            return candidate
        }
        return provider == "claude" ? "l" : "m"
    }

    private static func frameDimensions(forLegacyCardSize size: String) -> (w: Int, h: Int) {
        switch size {
        case "l": (12, 3)
        case "s": (12, 1)
        default: (6, 2)
        }
    }

    private static func defaultWindow(for provider: String) -> String {
        switch provider {
        case "claude", "antigravity": "5h"
        case "cursor": "total"
        default: "highest"
        }
    }

    private static func defaultBrandToken(for provider: String) -> String {
        switch provider {
        case "claude": "coral"
        case "codex": "mono"
        case "cursor": "lavender"
        case "antigravity": "sky"
        default: "neutral"
        }
    }

    private static func providerDisplayName(_ provider: String) -> String {
        switch provider {
        case "claude": "Claude"
        case "codex": "Codex"
        case "cursor": "Cursor"
        case "antigravity": "Antigravity"
        default: provider.capitalized
        }
    }

    private static func screenId(forLegacyTab tab: String, available: [LayoutScreen]) -> String {
        let preferred: String
        switch tab {
        case "dashboard": preferred = "screen-dashboard"
        case "usage": preferred = "screen-usage"
        case "system": preferred = "screen-system"
        case "shelf": preferred = "screen-shelf"
        default: preferred = available.first?.id ?? "screen-usage"
        }
        if available.contains(where: { $0.id == preferred }) {
            return preferred
        }
        return available.first?.id ?? "screen-usage"
    }
}
