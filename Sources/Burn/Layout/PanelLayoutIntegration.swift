import AppKit

extension AccountTileID {
    var layoutSource: LayoutSourceRef {
        switch self {
        case .account(let id):
            LayoutSourceRef(domain: .account, targetId: id)
        case .group(let id):
            LayoutSourceRef(domain: .accountGroup, targetId: id)
        case .member(let group, let account):
            LayoutSourceRef(domain: .account, targetId: account, qualifier: group)
        }
    }

    init?(layoutSource source: LayoutSourceRef) {
        switch source.domain {
        case .account:
            if let group = source.qualifier {
                self = .member(group: group, account: source.targetId)
            } else {
                self = .account(source.targetId)
            }
        case .accountGroup:
            self = .group(source.targetId)
        default:
            return nil
        }
    }
}

@MainActor
extension AppModel {
    /// Resolves an authored placement directly, independently of the default panel projection.
    func layoutAccountTile(for source: LayoutSourceRef) -> AccountTile? {
        guard let id = AccountTileID(layoutSource: source) else { return nil }
        let preferences = settings.accountSettings
        switch id {
        case .account(let account):
            return AccountTile(id: id, content: .account(layoutMember(account)))
        case .member(let group, let account):
            let belongs = preferences.groups.contains { $0.id == group && $0.accountIDs.contains(account) }
            return AccountTile(id: id, content: .account(layoutMember(account, available: belongs)))
        case .group(let groupID):
            guard let group = preferences.groups.first(where: { $0.id == groupID }) else { return nil }
            let members = group.accountIDs.filter { preferences.preferences[$0]?.showsInPanel != false }
            return AccountTile(id: id, content: .group(group, members.map { layoutMember($0) }))
        }
    }

    private func layoutMember(_ id: AccountID, available: Bool = true) -> AccountTileMember {
        var member = tileMember(id, snapshot: available ? accounts.snapshots[id] : nil)
        if settings.accountSettings.preferences[id]?.showsInPanel == false {
            member = tileMember(id)
        }
        return member
    }

    var panelWidgetCatalog: LayoutWidgetCatalog {
        var catalog = LayoutWidgetCatalog.standard(includesProxy: false)
        let preferences = settings.accountSettings
        let remembered = Set(preferences.preferences.keys).union(preferences.groups.flatMap(\.accountIDs))
        let known = Set(panelAccounts.map(\.id))
        let members = panelAccounts + remembered.subtracting(known).sorted().map { tileMember($0) }
        let byID = Dictionary(uniqueKeysWithValues: members.map { ($0.id, $0) })

        func add(_ id: AccountTileID, kind: LayoutWidgetKind, title: String, subtitle: String?,
                 symbol: String, style: LayoutStyleToken?, metrics: [LayoutMetricOption] = []) {
            let source = id.layoutSource
            let option = LayoutSourceOption(source: source, title: title, symbol: symbol,
                                            subtitle: subtitle, style: style, metrics: metrics)
            catalog.sources.append(option)
            catalog.items.append(LayoutCatalogItem(id: option.id, categoryId: LayoutWidgetCatalog.accountsCategory.id,
                                                   title: title, subtitle: subtitle ?? "", symbol: symbol, kind: kind,
                                                   source: source))
        }

        func addMember(_ member: AccountTileMember, group: AccountGroup? = nil) {
            let id = group.map { AccountTileID.member(group: $0.id, account: member.id) } ?? .account(member.id)
            let metrics = member.provider.map { LayoutWidgetCatalog.providerMetrics($0.rawValue) } ?? []
            let extra = member.state?.limits?.windows.filter { window in !metrics.contains { $0.id == window.id } } ?? []
            add(id, kind: .accountCard, title: member.name, subtitle: group?.name ?? member.provider?.name,
                symbol: member.icon.flatMap(AccountIcon.init)?.symbol ?? "person.fill",
                style: member.color.map { LayoutStyleToken(surfaceToken: $0.rawValue) },
                metrics: metrics + extra.map { .init(id: $0.id, title: $0.label) })
        }

        for member in members { addMember(member) }
        for group in preferences.groups {
            add(.group(group.id), kind: .accountGroupSummary, title: group.name, subtitle: nil,
                symbol: group.icon.flatMap(AccountIcon.init)?.symbol ?? "person.2.fill",
                style: LayoutStyleToken(surfaceToken: group.color))
            for id in group.accountIDs {
                if let member = byID[id] { addMember(member, group: group) }
            }
        }
        if !members.isEmpty || !preferences.groups.isEmpty {
            catalog.categories.insert(LayoutWidgetCatalog.accountsCategory, at: catalog.categories.count - 1)
        }
        catalog.sources = catalog.sources.map { option in
            guard option.source.domain == .provider,
                  let provider = ProviderID(rawValue: option.source.targetId) else { return option }
            var option = option
            for window in limits[provider]?.limits?.windows ?? [] where !option.metrics.contains(where: { $0.id == window.id }) {
                option.metrics.append(.init(id: window.id, title: window.label))
            }
            return option
        }
        catalog.sources += PanelSystemWidget.sources
        catalog.items += PanelSystemWidget.items
        extendLayoutCatalog?(&catalog)
        return catalog
    }

    /// Widget clicks the editor model hands over. Only safe, local actions: `https` links (the
    /// model already rejects anything else), a data refresh, copying a value, or a screen switch.
    func handleLayoutEvent(_ event: LayoutWidgetEvent) {
        switch event.action {
        case .openLink(let url):
            guard !isIsolated, LayoutClickAction.safeLink(url.absoluteString) != nil else { return }
            NSWorkspace.shared.open(url)
        case .refresh:
            refreshPanelData()
        case .copyValue:
            guard !isIsolated, let value = layoutCopyValue(for: event.widget) else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
        case .showDetails:
            // Details of limits and spend live on the Usage screen, when the profile still has one.
            guard let layout, let usage = layout.profile.screens.first(where: { $0.builtInRole == .usage }) else { return }
            layout.showScreen(usage.id)
        case .none, .openScreen:
            break
        }
    }

    func migratedPanelLayout() -> LayoutDocument {
        // Leave the default profile's themeRef unset so Settings -> Theme stays authoritative
        // until the user assigns a dedicated profile theme.
        var snapshot = LegacyLayoutConverter.snapshot(from: settings, selectedThemeId: nil)
        snapshot.providerOrder = orderedProviders.map(\.rawValue)
        let dashboard = accountTiles(for: .dashboard)
        let usage = accountTiles(for: .usage)
        snapshot.connectedProviders = dashboard.compactMap(\.legacyProvider).map(\.rawValue)
        var document = LegacyLayoutConverter.convert(snapshot)
        var usageSnapshot = snapshot
        usageSnapshot.connectedProviders = usage.compactMap(\.legacyProvider).map(\.rawValue)
        usageSnapshot.panelHidden = []
        let convertedUsage = LegacyLayoutConverter.convert(usageSnapshot).profiles[0].screens.first { $0.builtInRole == .usage }
        let templates = LegacyLayoutConverter.convert(LegacyLayoutConverter.snapshot(from: settings)).profiles[0].screens
        for index in document.profiles[0].screens.indices {
            var screen = document.profiles[0].screens[index]
            switch screen.builtInRole {
            case .dashboard:
                seedAccounts(dashboard, before: .resourceOverview, on: &screen)
            case .usage:
                if let convertedUsage { screen = convertedUsage }
                seedAccounts(usage, before: .spendSummary, on: &screen)
            case .system:
                screen.widgets = PanelSystemWidget.defaultWidgets
            case .shelf, nil:
                break
            }
            if screen.builtInRole == .dashboard || screen.builtInRole == .usage,
               let sourceTemplates = templates.first(where: { $0.builtInRole == screen.builtInRole }) {
                let placed = Set(screen.widgets.map(\.id))
                screen.widgets += sourceTemplates.widgets.filter {
                    $0.source.domain == .provider && !placed.contains($0.id)
                }.map {
                    var widget = $0
                    widget.hidden = true
                    return widget
                }
            }
            document.profiles[0].screens[index] = screen
        }
        return LayoutEngine.normalize(document)
    }

    private func seedAccounts(_ tiles: [AccountTile], before kind: LayoutWidgetKind, on screen: inout LayoutScreen) {
        let tiles = tiles.filter { $0.legacyProvider == nil }
        guard let tail = screen.widgets.firstIndex(where: { $0.kind == kind }), !tiles.isEmpty else { return }
        let start = screen.widgets[tail].frame.y
        var y = start
        let widgets = tiles.map { tile in
            let kind: LayoutWidgetKind
            let height: Int
            switch tile.content {
            case .account:
                kind = .accountCard
                height = 2
            case .group(let group, let members):
                kind = .accountGroupSummary
                height = group.mode == .combined ? 2 : min(6, max(2, members.count * 2))
            }
            defer { y += height }
            return LayoutWidget(id: "w-\(UUID().uuidString.lowercased())", kind: kind, source: tile.id.layoutSource,
                                frame: LayoutFrame(x: 0, y: y, w: 12, h: height))
        }
        for index in tail..<screen.widgets.count { screen.widgets[index].frame.y += y - start }
        screen.widgets.insert(contentsOf: widgets, at: tail)
    }
}

extension LayoutWidgetCatalog {
    /// Readings the Mac offers beyond the standard CPU, memory and disk.
    fileprivate static var macReadingItems: [LayoutCatalogItem] {
        PanelSystemWidget.additional.map { target, title, symbol, size in
            LayoutCatalogItem(id: "system-\(target)", categoryId: systemCategory.id, title: title, symbol: symbol,
                              kind: .resourceMetric, source: LayoutSourceRef(domain: .system, targetId: target), size: size)
        }
    }
}

enum PanelSystemWidget {
    static var sources: [LayoutSourceOption] {
        additional.map { target, title, symbol, _ in
            LayoutSourceOption(source: LayoutSourceRef(domain: .system, targetId: target), title: title, symbol: symbol)
        }
    }

    static var items: [LayoutCatalogItem] { LayoutWidgetCatalog.macReadingItems }

    static let additional: [(String, String, String, (w: Int, h: Int))] = [
        ("battery", "Battery", "battery.75percent", (6, 2)),
        ("network", "Network", "network", (6, 2)),
        ("apps", "Top apps", "list.bullet", (12, 4)),
    ]

    static var defaultWidgets: [LayoutWidget] {
        let items: [(String, Int, Int, Int, Int, LayoutStyleToken)] = [
            ("disk", 0, 0, 12, 2, .mono),
            ("cpu", 0, 2, 6, 2, .accent), ("memory", 6, 2, 6, 2, .lavender),
            ("battery", 0, 4, 6, 2, .sky), ("network", 6, 4, 6, 2, .coral),
            ("apps", 0, 6, 12, 4, .neutral),
        ]
        return items.map { target, x, y, w, h, style in
            LayoutWidget(id: "w-system-\(target)", kind: .resourceMetric,
                         source: .init(domain: .system, targetId: target), frame: .init(x: x, y: y, w: w, h: h),
                         themeRef: .init(surfaceToken: style.rawValue))
        }
    }
}
