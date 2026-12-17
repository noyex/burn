import Foundation

/// A section of the widget library.
struct LayoutCatalogCategory: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let symbol: String
}

/// One value a source can show, e.g. a provider's weekly window.
struct LayoutMetricOption: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
}

/// A data source widgets can bind to, with the metrics it offers.
struct LayoutSourceOption: Identifiable, Hashable, Sendable {
    let source: LayoutSourceRef
    let title: String
    let symbol: String
    var subtitle: String?
    /// Suggested block fill, e.g. a provider's brand token.
    var style: LayoutStyleToken?
    var metrics: [LayoutMetricOption] = []

    var id: String { Self.key(source) }

    static func key(_ source: LayoutSourceRef) -> String {
        if let qualifier = source.qualifier {
            return "\(source.domain.rawValue):member:\(source.targetId.utf8.count):\(source.targetId):\(qualifier)"
        }
        return "\(source.domain.rawValue):source:\(source.targetId)"
    }
}

/// A suggested web page for the "Open a web page" click action. Users may also type their own `https` link.
struct LayoutLinkOption: Identifiable, Hashable, Sendable {
    let title: String
    let url: URL
    var id: String { url.absoluteString }
}

/// One entry of the widget library: a ready widget the user adds with a click.
struct LayoutCatalogItem: Identifiable, Hashable, Sendable {
    let id: String
    let categoryId: String
    let title: String
    var subtitle: String = ""
    let symbol: String
    let kind: LayoutWidgetKind
    let source: LayoutSourceRef
    var width: Int
    var height: Int
    var style: LayoutStyleToken?
    var options: [String: LayoutOptionValue] = [:]
    var keywords: [String] = []

    init(
        id: String,
        categoryId: String,
        title: String,
        subtitle: String = "",
        symbol: String,
        kind: LayoutWidgetKind,
        source: LayoutSourceRef,
        size: (w: Int, h: Int)? = nil,
        style: LayoutStyleToken? = nil,
        options: [String: LayoutOptionValue] = [:],
        keywords: [String] = []
    ) {
        self.id = id
        self.categoryId = categoryId
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.kind = kind
        self.source = source
        let fallback = kind.defaultSize
        self.width = size?.w ?? fallback.w
        self.height = size?.h ?? fallback.h
        self.style = style
        self.options = options
        self.keywords = keywords
    }

    /// A fresh widget instance for this entry. The engine finds it a free slot.
    func makeWidget(id: String) -> LayoutWidget {
        LayoutWidget(
            id: id,
            kind: kind,
            title: nil,
            source: source,
            frame: LayoutFrame(x: 0, y: 0, w: width, h: height),
            themeRef: style.map { LayoutThemeReference(surfaceToken: $0.rawValue) },
            options: options.isEmpty ? nil : options
        )
    }

    func matches(_ query: String) -> Bool {
        let terms = query.lowercased().split(whereSeparator: \.isWhitespace)
        guard !terms.isEmpty else { return true }
        let haystack = ([title, subtitle, kind.rawValue, source.targetId] + keywords).joined(separator: " ").lowercased()
        return terms.allSatisfy { haystack.contains($0) }
    }
}

/// Everything the editor can offer: library entries, bindable sources and suggested links.
/// The host builds one from live data (connected providers, accounts, proxies); `standard` needs none.
struct LayoutWidgetCatalog: Equatable, Sendable {
    var categories: [LayoutCatalogCategory]
    var items: [LayoutCatalogItem]
    var sources: [LayoutSourceOption]
    var links: [LayoutLinkOption]

    init(
        categories: [LayoutCatalogCategory],
        items: [LayoutCatalogItem],
        sources: [LayoutSourceOption],
        links: [LayoutLinkOption] = []
    ) {
        self.categories = categories
        self.items = items
        self.sources = sources
        self.links = links
    }

    // MARK: Lookups

    func sourceOption(_ source: LayoutSourceRef) -> LayoutSourceOption? {
        let key = LayoutSourceOption.key(source)
        return sources.first { $0.id == key }
    }

    func sourceTitle(_ source: LayoutSourceRef) -> String? { sourceOption(source)?.title }
    func sourceSymbol(_ source: LayoutSourceRef) -> String? { sourceOption(source)?.symbol }

    /// Sources a widget of `kind` can bind to.
    func sources(for kind: LayoutWidgetKind) -> [LayoutSourceOption] {
        let domains = Self.domains(for: kind)
        return sources.filter { domains.contains($0.source.domain) }
    }

    func metrics(for source: LayoutSourceRef) -> [LayoutMetricOption] {
        sourceOption(source)?.metrics ?? []
    }

    func displayStyles(for kind: LayoutWidgetKind) -> [LayoutDisplayStyle] {
        switch kind {
        case .providerCard, .providerTile, .accountCard, .accountGroupSummary:
            [.automatic, .number, .bar, .ring, .compact]
        case .resourceMetric:
            [.automatic, .number, .bar, .ring]
        case .usageBreakdown, .spendSummary:
            [.automatic, .number, .chart, .compact]
        case .resourceOverview, .proxyStatus:
            [.automatic, .bar, .compact]
        case .toolLauncher, .shelfPreview, .custom:
            [.automatic, .compact]
        }
    }

    /// Library sections that have entries matching `query`, in catalog order.
    func search(_ query: String, category: String? = nil) -> [(category: LayoutCatalogCategory, items: [LayoutCatalogItem])] {
        categories.compactMap { cat in
            guard category == nil || category == cat.id else { return nil }
            let hits = items.filter { $0.categoryId == cat.id && $0.matches(query) }
            return hits.isEmpty ? nil : (cat, hits)
        }
    }

    func kindTitle(_ kind: LayoutWidgetKind) -> String { Self.kindTitles[kind] ?? "Widget" }
    func kindSymbol(_ kind: LayoutWidgetKind) -> String { Self.kindSymbols[kind] ?? "square" }

    static func domains(for kind: LayoutWidgetKind) -> Set<LayoutSourceDomain> {
        switch kind {
        case .providerCard, .providerTile: [.provider]
        case .accountCard: [.account, .provider]
        case .accountGroupSummary: [.accountGroup, .account]
        case .usageBreakdown: [.usage, .provider]
        case .spendSummary: [.spend, .usage]
        case .proxyStatus: [.proxy]
        case .resourceMetric, .resourceOverview: [.system]
        case .toolLauncher, .shelfPreview: [.tools]
        case .custom: Set(LayoutSourceDomain.allCases)
        }
    }

    private static let kindTitles: [LayoutWidgetKind: String] = [
        .providerCard: "Limit card", .providerTile: "Limit tile", .accountCard: "Account",
        .accountGroupSummary: "Account group", .usageBreakdown: "Usage", .spendSummary: "Spend",
        .proxyStatus: "Proxy", .resourceMetric: "Reading", .resourceOverview: "System",
        .toolLauncher: "Shortcut", .shelfPreview: "Shelf", .custom: "Note",
    ]

    private static let kindSymbols: [LayoutWidgetKind: String] = [
        .providerCard: "gauge.with.dots.needle.50percent", .providerTile: "square.grid.2x2.fill",
        .accountCard: "person.fill", .accountGroupSummary: "person.2.fill", .usageBreakdown: "chart.bar.fill",
        .spendSummary: "dollarsign.circle.fill", .proxyStatus: "network", .resourceMetric: "gauge.with.needle",
        .resourceOverview: "cpu", .toolLauncher: "bolt.fill", .shelfPreview: "photo.stack", .custom: "text.alignleft",
    ]
}

// MARK: - Standard catalog

extension LayoutWidgetCatalog {
    /// An account the host knows about, for account widgets.
    struct Account: Hashable, Sendable {
        let id: String
        let name: String
        let provider: String
    }

    static let limitsCategory = LayoutCatalogCategory(id: "limits", title: "Limits", symbol: "gauge.with.dots.needle.50percent")
    static let spendCategory = LayoutCatalogCategory(id: "spend", title: "Spend and usage", symbol: "chart.bar.fill")
    static let systemCategory = LayoutCatalogCategory(id: "system", title: "System", symbol: "cpu")
    static let accountsCategory = LayoutCatalogCategory(id: "accounts", title: "Accounts", symbol: "person.2.fill")
    static let toolsCategory = LayoutCatalogCategory(id: "tools", title: "Shortcuts", symbol: "bolt.fill")

    /// The built-in library: every provider Burn supports, spend, system readings and shortcuts.
    /// Needs no live data, so it also drives the standalone preview.
    static func standard(
        providers: [String] = LegacyLayoutConverter.knownProviders,
        accounts: [Account] = [],
        includesProxy: Bool = true
    ) -> LayoutWidgetCatalog {
        var items: [LayoutCatalogItem] = []
        var sources: [LayoutSourceOption] = []
        var links: [LayoutLinkOption] = []

        for provider in providers {
            let name = providerName(provider)
            let style = LayoutStyleToken(surfaceToken: brandToken(provider))
            let source = LayoutSourceRef(domain: .provider, targetId: provider)
            sources.append(LayoutSourceOption(source: source, title: name, symbol: "gauge.with.dots.needle.50percent",
                                              subtitle: "Limits", style: style, metrics: providerMetrics(provider)))
            items.append(LayoutCatalogItem(
                id: "provider-tile-\(provider)", categoryId: limitsCategory.id, title: name, subtitle: "What's left, big",
                symbol: "square.grid.2x2.fill", kind: .providerTile, source: source, style: style,
                keywords: ["limit", "tile", "percent", provider]))
            items.append(LayoutCatalogItem(
                id: "provider-card-\(provider)", categoryId: limitsCategory.id, title: "\(name) card",
                subtitle: "Every window with resets", symbol: "gauge.with.dots.needle.50percent", kind: .providerCard,
                source: source, size: (12, 2), style: style, keywords: ["limit", "card", "windows", provider]))
            if let url = providerLink(provider) {
                links.append(LayoutLinkOption(title: "\(name) usage page", url: url))
            }
        }

        let spendToday = LayoutSourceRef(domain: .spend, targetId: "summary", scope: "today")
        sources.append(LayoutSourceOption(source: spendToday, title: "Spend", symbol: "dollarsign.circle.fill",
                                          style: .accent, metrics: [
                                              .init(id: "today", title: "Today"), .init(id: "week", title: "This week"),
                                              .init(id: "month", title: "This month"),
                                          ]))
        let usage = LayoutSourceRef(domain: .usage, targetId: "models")
        sources.append(LayoutSourceOption(source: usage, title: "Usage by model", symbol: "chart.bar.fill", metrics: [
            .init(id: "tokens", title: "Tokens"), .init(id: "cost", title: "Cost"),
        ]))
        let usageProviders = LayoutSourceRef(domain: .usage, targetId: "providers")
        sources.append(LayoutSourceOption(source: usageProviders, title: "Usage by provider", symbol: "chart.pie.fill",
                                          metrics: [.init(id: "tokens", title: "Tokens"), .init(id: "cost", title: "Cost")]))
        items += [
            LayoutCatalogItem(id: "spend-today", categoryId: spendCategory.id, title: "Spend today",
                              subtitle: "Cost so far with a bar chart", symbol: "dollarsign.circle.fill",
                              kind: .spendSummary, source: spendToday, style: .accent,
                              options: [LayoutOptionKey.metric: .string("today")], keywords: ["money", "cost", "dollars"]),
            LayoutCatalogItem(id: "spend-week", categoryId: spendCategory.id, title: "Spend this week",
                              symbol: "calendar", kind: .spendSummary, source: spendToday, size: (6, 2), style: .accent,
                              options: [LayoutOptionKey.metric: .string("week")], keywords: ["money", "cost", "weekly"]),
            LayoutCatalogItem(id: "usage-models", categoryId: spendCategory.id, title: "Usage by model",
                              subtitle: "Tokens per model", symbol: "chart.bar.fill", kind: .usageBreakdown,
                              source: usage, keywords: ["tokens", "models", "breakdown"]),
            LayoutCatalogItem(id: "usage-providers", categoryId: spendCategory.id, title: "Usage by provider",
                              symbol: "chart.pie.fill", kind: .usageBreakdown, source: usageProviders, size: (6, 3),
                              keywords: ["tokens", "providers", "breakdown"]),
        ]

        let systemOverview = LayoutSourceRef(domain: .system, targetId: "overview")
        sources.append(LayoutSourceOption(source: systemOverview, title: "System", symbol: "cpu"))
        items.append(LayoutCatalogItem(id: "system-overview", categoryId: systemCategory.id, title: "System overview",
                                       subtitle: "CPU, memory and disk in one row", symbol: "cpu",
                                       kind: .resourceOverview, source: systemOverview,
                                       options: ["stats": .stringList(LegacyLayoutConverter.knownStats)],
                                       keywords: ["cpu", "memory", "disk", "ram"]))
        for (stat, title, symbol) in [("cpu", "CPU", "cpu"), ("memory", "Memory", "memorychip"),
                                      ("disk", "Disk", "internaldrive")] {
            let source = LayoutSourceRef(domain: .system, targetId: stat)
            sources.append(LayoutSourceOption(source: source, title: title, symbol: symbol))
            items.append(LayoutCatalogItem(id: "system-\(stat)", categoryId: systemCategory.id, title: title,
                                           symbol: symbol, kind: .resourceMetric, source: source,
                                           keywords: ["system", stat]))
        }

        for account in accounts {
            let source = LayoutSourceRef(domain: .account, targetId: account.id)
            let style = LayoutStyleToken(surfaceToken: brandToken(account.provider))
            sources.append(LayoutSourceOption(source: source, title: account.name, symbol: "person.fill",
                                              subtitle: providerName(account.provider), style: style,
                                              metrics: providerMetrics(account.provider)))
            items.append(LayoutCatalogItem(id: "account-\(account.id)", categoryId: accountsCategory.id,
                                           title: account.name, subtitle: providerName(account.provider),
                                           symbol: "person.fill", kind: .accountCard, source: source, style: style,
                                           keywords: ["account", account.provider]))
        }
        if includesProxy {
            let proxy = LayoutSourceRef(domain: .proxy, targetId: "local")
            sources.append(LayoutSourceOption(source: proxy, title: "Local proxy", symbol: "network"))
            items.append(LayoutCatalogItem(id: "proxy-local", categoryId: accountsCategory.id, title: "Proxy status",
                                           subtitle: "Is the local proxy up", symbol: "network", kind: .proxyStatus,
                                           source: proxy, keywords: ["proxy", "server", "status"]))
        }

        for (target, title, subtitle, symbol) in [
            ("refresh", "Refresh all", "Fetch every limit now", "arrow.clockwise"),
            ("settings", "Settings", "Open Burn's settings", "gearshape.fill"),
            ("shelf", "Shelf", "Latest screenshots", "photo.stack"),
        ] {
            let source = LayoutSourceRef(domain: .tools, targetId: target)
            sources.append(LayoutSourceOption(source: source, title: title, symbol: symbol))
            items.append(LayoutCatalogItem(id: "tool-\(target)", categoryId: toolsCategory.id, title: title,
                                           subtitle: subtitle, symbol: symbol,
                                           kind: target == "shelf" ? .shelfPreview : .toolLauncher,
                                           source: source, keywords: ["shortcut", "button", target]))
        }
        items.append(LayoutCatalogItem(id: "note", categoryId: toolsCategory.id, title: "Note",
                                       subtitle: "A title and an icon, nothing else", symbol: "text.alignleft",
                                       kind: .custom, source: LayoutSourceRef(domain: .tools, targetId: "note"),
                                       size: (6, 1), keywords: ["label", "text", "heading", "spacer"]))
        sources.append(LayoutSourceOption(source: LayoutSourceRef(domain: .tools, targetId: "note"),
                                          title: "Note", symbol: "text.alignleft"))

        let categories = [limitsCategory, spendCategory, systemCategory, accountsCategory, toolsCategory]
            .filter { cat in items.contains { $0.categoryId == cat.id } }
        return LayoutWidgetCatalog(categories: categories, items: items, sources: sources, links: links)
    }

    static func providerName(_ provider: String) -> String {
        ProviderID(rawValue: provider)?.name ?? provider.capitalized
    }

    static func brandToken(_ provider: String) -> String? {
        ProviderID(rawValue: provider)?.brandColor.rawValue
    }

    static func providerMetrics(_ provider: String) -> [LayoutMetricOption] {
        let closest = LayoutMetricOption(id: "closest", title: "Closest to limit")
        switch provider {
        case "claude":
            return [closest, .init(id: "5h", title: "5 hours"), .init(id: "week", title: "Week"),
                    .init(id: "week_opus", title: "Opus week"), .init(id: "week_sonnet", title: "Sonnet week")]
        case "codex":
            return [closest, .init(id: "5h", title: "5 hours"), .init(id: "week", title: "Week")]
        case "cursor":
            return [closest, .init(id: "total", title: "Month"), .init(id: "auto", title: "Auto"),
                    .init(id: "api", title: "API")]
        default:
            return [closest]
        }
    }

    private static func providerLink(_ provider: String) -> URL? {
        switch provider {
        case "claude": URL(string: "https://claude.ai/settings/usage")
        case "codex": URL(string: "https://chatgpt.com/codex/settings/usage")
        case "cursor": URL(string: "https://cursor.com/dashboard")
        default: nil
        }
    }
}
