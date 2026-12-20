import SwiftUI

/// Renders the persisted widget instance against the app's shared data stores.
struct PanelLayoutWidget: View {
    let app: AppModel
    let context: LayoutWidgetContext
    var openTool: (String) -> Void = { _ in }

    @PanelTheme private var theme

    private var widget: LayoutWidget { context.widget }
    private var source: LayoutSourceRef { widget.source }

    var body: some View {
        switch widget.kind {
        case .providerCard, .providerTile:
            if let provider = ProviderID(rawValue: source.targetId), source.domain == .provider {
                let member = app.layoutProviderMember(provider, widget: widget)
                PanelRateWidget(context: context, member: member)
            } else {
                unavailable
            }
        case .accountCard, .accountGroupSummary:
            if let tile = app.layoutAccountTile(for: source) {
                if case .account(let member) = tile.content {
                    // One account reads like a provider card: big number, meter, fits the cell's size.
                    PanelRateWidget(context: context.colored(member.color), member: member)
                } else {
                    AccountTileView(tile: tile, layout: context)
                }
            } else if source.domain == .provider, let provider = ProviderID(rawValue: source.targetId) {
                PanelRateWidget(context: context, member: app.layoutProviderMember(provider, widget: widget))
            } else {
                unavailable
            }
        case .resourceMetric, .resourceOverview:
            PanelResourceWidget(monitor: app.system, context: context)
        case .usageBreakdown, .spendSummary:
            PanelUsageWidget(app: app, context: context)
        case .toolLauncher:
            if source.domain == .tools, ["refresh", "settings"].contains(source.targetId), widget.clickAction == .none {
                Button { openTool(source.targetId) } label: { LayoutWidgetBlock(context: context) { _ in EmptyView() } }
                    .buttonStyle(PressStyle())
                    .accessibilityLabel(context.title)
            } else {
                LayoutWidgetBlock(context: context) { _ in EmptyView() }
            }
        case .shelfPreview:
            LayoutWidgetBlock(context: context) { ink in
                Text("\(app.shelf.items.count) screenshots").font(theme.font(12)).foregroundStyle(ink)
            }
        case .proxyStatus:
            if let summary = app.layoutProxySummary(for: source) {
                PanelProxyWidget(summary: summary, context: context)
            } else {
                unavailable
            }
        case .custom:
            LayoutWidgetBlock(context: context) { _ in EmptyView() }
        }
    }

    private var unavailable: some View {
        LayoutWidgetBlock(context: context) { _ in Text("Source unavailable").font(theme.font(11)).opacity(0.75) }
    }
}

extension AppModel {
    func layoutProviderMember(_ provider: ProviderID, widget: LayoutWidget) -> AccountTileMember {
        let id = Account.localID(provider)
        let snapshot = accounts.snapshots[id]
        let state = snapshot?.state
        let hidden: Set<String>
        if case .stringList(let ids) = widget.options?["hiddenWindows"] { hidden = Set(ids) }
        else { hidden = settings.hiddenCardWindows(provider) }
        let windows = state?.limits?.windows.filter { $0.percent.isFinite } ?? []
        let metric = widget.metric ?? widget.source.scope ?? settings.cardWindow(provider)
        let primary = windows.first { $0.id == metric } ?? windows.max { $0.percent < $1.percent }
        let shown = primary.map { [$0] + LimitWindow.cardSecondaries(windows, primary: $0, hidden: hidden) } ?? []
        return AccountTileMember(id: id, provider: provider, name: provider.name, color: settings.cardColor(provider),
                                 icon: nil, state: state ?? .signedOut, windows: shown)
    }

    func layoutPeriod(for widget: LayoutWidget) -> Period {
        let selection = widget.kind == .spendSummary
            ? (widget.metric ?? widget.source.scope).flatMap(Period.init(rawValue:)) : nil
        return selection ?? period
    }

    func spendPeriodBinding(for widget: LayoutWidget) -> Binding<Period> {
        Binding(get: { self.layoutPeriod(for: widget) }, set: { period in
            self.layout?.setSpendPeriod(period, widgetId: widget.id)
        })
    }

    func layoutUsageSummary(for widget: LayoutWidget) -> UsageSummary? {
        let requested = layoutPeriod(for: widget)
        return layoutUsage[requested] ?? (usage?.period == requested ? usage : nil)
    }

    func layoutCopyValue(for widget: LayoutWidget) -> String? {
        switch widget.kind {
        case .providerCard, .providerTile, .accountCard:
            let member: AccountTileMember
            if widget.source.domain == .provider, let provider = ProviderID(rawValue: widget.source.targetId) {
                member = layoutProviderMember(provider, widget: widget)
            } else if let tile = layoutAccountTile(for: widget.source), case .account(let account) = tile.content {
                member = account
            } else {
                return nil
            }
            return PanelRateWidget.primaryWindow(member, metric: widget.metric).map { "\($0.left)%" }
        case .accountGroupSummary:
            guard let tile = layoutAccountTile(for: widget.source), case .group(_, let members) = tile.content else { return nil }
            let now = Date.now
            return "\(members.count { $0.availability(at: now) == .available }) of \(members.count) accounts available"
        case .spendSummary:
            return layoutUsageSummary(for: widget).map { Format.money($0.cost) }
        case .usageBreakdown:
            return layoutUsageSummary(for: widget).map {
                widget.metric == "cost" ? Format.money($0.cost) : Format.tokens($0.tokens)
            }
        case .resourceMetric:
            return PanelResourceWidget.reading(widget.source.targetId, snapshot: system.snapshot)?.text
        case .shelfPreview:
            return "\(shelf.items.count) screenshots"
        case .proxyStatus:
            return layoutProxySummary(for: widget.source)?.copyValue
        case .resourceOverview, .toolLauncher, .custom:
            return nil
        }
    }
}

extension LayoutWidgetContext {
    /// Paints the widget in an account's color unless the user gave the widget its own style.
    func colored(_ color: CardColor?) -> LayoutWidgetContext {
        guard widget.themeRef?.surfaceToken == nil, let color else { return self }
        var widget = widget
        widget.themeRef = LayoutThemeReference(themeId: widget.themeRef?.themeId, appearance: widget.themeRef?.appearance,
                                               surfaceToken: color.rawValue)
        return LayoutWidgetContext(widget: widget, catalog: catalog, size: size, columns: columns, rows: rows,
                                   isEditing: isEditing)
    }
}

struct PanelRateWidget: View {
    let context: LayoutWidgetContext
    let member: AccountTileMember
    @PanelTheme private var theme

    static func primaryWindow(_ member: AccountTileMember, metric: String?) -> LimitWindow? {
        if metric == "closest" || metric == Settings.highest {
            return member.state?.limits?.windows.filter { $0.percent.isFinite }.max { $0.percent < $1.percent }
        }
        return member.state?.limits?.windows.first(where: { $0.id == metric && $0.percent.isFinite }) ?? member.windows.first
    }

    var body: some View {
        let widget = context.widget
        let primary = Self.primaryWindow(member, metric: widget.metric)
        let detail = member.status == "Connected" ? member.state?.limits?.plan : member.status
        LayoutWidgetBlock(context: context, detail: detail, provider: member.icon == nil ? member.provider : nil) { ink in
            if let primary {
                limits(primary, ink: ink)
            } else if case .loading = member.state {
                Pulse { theme.pill.fill(ink.opacity(0.18)).frame(width: 56, height: 8) }
            } else {
                Text(member.status).font(theme.font(11)).opacity(0.75).lineLimit(1)
            }
        }
        .environment(\.blockLevel, primary.map { Double($0.left) / 100 })
    }

    @ViewBuilder
    private func limits(_ primary: LimitWindow, ink: Color) -> some View {
        let widget = context.widget
        let value = primary.left == 0 && primary.percent < 100 ? "<1%" : "\(primary.left)%"
        let compact = context.size.height < 80 || widget.display == .compact
        let others = member.windows.filter { $0.id != primary.id }
        if compact {
            HStack(spacing: 4) {
                Text(primary.label).lineLimit(1).opacity(0.75)
                Spacer(minLength: 0)
                Text(value).fontWeight(.bold).themeDigits(theme)
            }
            .font(theme.font(11))
        } else {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if widget.display == .ring {
                        LayoutRing(fraction: Double(primary.left) / 100, ink: ink)
                            .frame(width: 28, height: 28)
                    }
                    Text(value)
                        .font(theme.font(widget.display == .bar ? 16 : 27, .display)).themeDigits(theme)
                    if context.size.width >= 145 {
                        Text(primary.label).font(theme.font(11)).opacity(0.75).lineLimit(1)
                    }
                }
                if widget.display == .bar {
                    RemainingBar(fraction: Double(primary.left) / 100, ink: ink)
                }
                let reset = Format.reset(primary.resetsAt)
                if !reset.isEmpty {
                    Text(reset == "now" ? "Reset due" : "Resets \(reset)")
                        .font(theme.font(10)).opacity(0.75).lineLimit(1)
                }
                if !others.isEmpty {
                    let count = max(1, Int((context.size.height - 105) / 18) + 1)
                    ForEach(others.prefix(widget.kind == .providerTile ? 1 : count)) { window in
                        HStack(spacing: 4) {
                            Text(window.label).opacity(0.75).lineLimit(1)
                            Spacer(minLength: 0)
                            Text("\(window.left)%").fontWeight(.bold).themeDigits(theme)
                        }
                        .font(theme.font(10))
                    }
                }
                if context.size.height >= 140, let lastUsed = member.state?.limits?.lastUsedAt {
                    Text("Last used \(lastUsed.formatted(.relative(presentation: .named)))")
                        .font(theme.font(10)).opacity(0.75).lineLimit(1)
                }
            }
        }
    }
}

private struct PanelUsageWidget: View {
    let app: AppModel
    let context: LayoutWidgetContext
    @PanelTheme private var theme

    var body: some View {
        let widget = context.widget
        let summary = app.layoutUsageSummary(for: widget)
        let period = widget.kind == .spendSummary ? app.spendPeriodBinding(for: widget) : nil
        LayoutWidgetBlock(context: context, detail: summary?.period.title, period: period) { ink in
            if let summary, app.hasUsage {
                if widget.kind == .spendSummary { spend(summary, ink: ink) }
                else { breakdown(summary, ink: ink) }
            } else if let percent = app.importPercent {
                ProgressView(value: Double(percent), total: 100) { Text("Importing usage…").font(theme.font(11)) }.tint(ink)
            } else {
                Text(app.usageError ?? (app.hasUsage ? "Loading usage…" : "No local usage yet"))
                    .font(theme.font(11)).opacity(0.75).lineLimit(2)
            }
        }
    }

    private func spend(_ summary: UsageSummary, ink: Color) -> some View {
        let display = context.widget.display
        let short = context.size.height < 100
        return VStack(alignment: .leading, spacing: short ? 2 : 5) {
            HStack(alignment: .lastTextBaseline, spacing: 5) {
                Text(Format.money(summary.cost)).font(theme.font(short || display == .compact ? 17 : 29, .display))
                    .themeDigits(theme).lineLimit(1).minimumScaleFactor(0.65)
                    .hoverTip("Estimated at API list prices")
                if context.size.width >= 190 {
                    Spacer(minLength: 0)
                    Text("\(Format.tokens(summary.tokens)) tokens").font(theme.font(10)).opacity(0.75).lineLimit(1)
                }
            }
            .layoutPriority(1)
            if display == .chart || (display == .automatic && context.size.width >= 130) {
                SpendBars(usage: summary, ink: ink).frame(maxHeight: 38)
            }
        }
    }

    private func breakdown(_ summary: UsageSummary, ink: Color) -> some View {
        let costs = context.widget.metric == "cost"
        let provider = context.widget.source.targetId == "providers" ? nil : ProviderID(rawValue: context.widget.source.targetId)
        let providers = provider.map { [$0] } ?? ProviderID.allCases
        let byProvider = context.widget.source.targetId == "providers" || provider != nil
        let values: [(String, Double)] = byProvider
            ? providers.map { ($0.name, costs ? summary.byProvider[$0, default: 0] : Double(summary.tokensByProvider[$0, default: 0])) }
            : (costs ? summary.costByModel : summary.tokensByModel.mapValues(Double.init)).map { ($0.key, $0.value) }
        let ranked = values.filter { $0.1 > 0 }.sorted { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 > $1.1 }
        let total = ranked.reduce(0) { $0 + $1.1 }
        return VStack(alignment: .leading, spacing: 5) {
            if ranked.isEmpty { Text("No usage in this period").font(theme.font(11)).opacity(0.75) }
            ForEach(Array(ranked.prefix(max(1, Int((context.size.height - 44) / 20)))), id: \.0) { title, value in
                HStack(spacing: 5) {
                    Text(title).lineLimit(1)
                    Spacer(minLength: 3)
                    if context.size.width > 145, context.widget.display != .number, context.widget.display != .compact {
                        RemainingBar(fraction: value / total, ink: ink).frame(width: context.size.width * 0.21)
                    }
                    Text(costs ? Format.money(value) : Format.tokens(Int64(value))).themeDigits(theme).lineLimit(1)
                }
                .font(theme.font(11))
            }
        }
    }
}

struct PanelResourceWidget: View {
    let monitor: SystemMonitor
    let context: LayoutWidgetContext
    @PanelTheme private var theme

    static func reading(_ target: String, snapshot: SystemSnapshot) -> (text: String, fraction: Double?)? {
        switch target {
        case "cpu":
            snapshot.cpu.map { ("\(Int($0.rounded()))%", $0 / 100) }
        case "memory":
            snapshot.memory.map { ("\(Format.memory($0.used)) / \(Format.memory($0.total))", Double($0.used) / Double(max($0.total, 1))) }
        case "disk":
            snapshot.disk.map { ("\(Format.bytes($0.free)) free", Double($0.used) / Double(max($0.total, 1))) }
        case "battery":
            snapshot.battery.map { ("\($0.percent)%", Double($0.percent) / 100) }
        case "network":
            snapshot.network.map { ("↓ \(Format.rate($0.down)) · ↑ \(Format.rate($0.up))", nil) }
        default:
            nil
        }
    }

    var body: some View {
        let widget = context.widget
        let target = widget.source.targetId
        let snapshot = monitor.snapshot
        LayoutWidgetBlock(context: context) { ink in
            if widget.kind == .resourceOverview {
                overview(snapshot, ink: ink)
            } else if target == "apps" {
                apps(snapshot)
            } else if let reading = Self.reading(target, snapshot: snapshot) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 5) {
                        if let fraction = reading.fraction, widget.display == .ring, context.size.height >= 80 {
                            LayoutRing(fraction: fraction, ink: ink).frame(width: 24, height: 24)
                        }
                        Text(reading.text).font(theme.font(context.sizeClass == .small ? 12 : 20, .bold))
                            .themeDigits(theme).lineLimit(target == "network" ? 2 : 1).minimumScaleFactor(0.6)
                    }
                    if context.size.height >= 85, widget.display == .automatic || widget.display == .bar {
                        if target == "cpu", widget.display == .automatic, !monitor.cpuHistory.isEmpty {
                            Sparkline(values: monitor.cpuHistory, ink: ink).frame(height: 17)
                        } else if let fraction = reading.fraction {
                            RemainingBar(fraction: fraction, ink: ink)
                        }
                    }
                }
            } else {
                Text(target == "battery" ? "No battery reading" : "Reading unavailable").font(theme.font(11)).opacity(0.75)
            }
        }
    }

    private func overview(_ snapshot: SystemSnapshot, ink: Color) -> some View {
        let configured: [String]
        if case .stringList(let stats) = context.widget.options?["stats"] { configured = stats }
        else { configured = context.widget.source.scope?.split(separator: ",").map(String.init) ?? LegacyLayoutConverter.knownStats }
        let stats = DashboardStat.allCases.filter { configured.contains($0.rawValue) }
        return HStack(alignment: .top, spacing: theme.gap) {
            ForEach(stats) { stat in
                let reading = Self.reading(stat.rawValue, snapshot: snapshot)
                VStack(alignment: .leading, spacing: 4) {
                    Text(stat.title).font(theme.font(10)).opacity(0.75)
                    Text(reading?.text ?? "Pending").font(theme.font(12, .bold)).themeDigits(theme)
                        .lineLimit(2).minimumScaleFactor(0.8)
                    if context.size.height >= 80, context.widget.display != .compact, let fraction = reading?.fraction {
                        RemainingBar(fraction: fraction, ink: ink)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func apps(_ snapshot: SystemSnapshot) -> some View {
        VStack(spacing: 6) {
            if snapshot.apps.isEmpty {
                Text("No app readings yet").font(theme.font(11)).opacity(0.75)
            }
            ForEach(snapshot.apps.prefix(max(1, Int((context.size.height - 38) / 25)))) { app in
                HStack {
                    Text(app.name).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(Format.memory(app.memory)).themeDigits(theme)
                }
                .font(theme.font(11))
            }
        }
    }
}

/// Renders the cached CLIProxyAPI status and account summary inside a themed layout cell.
struct PanelProxyWidget: View {
    let summary: CLIProxyStatusSummary
    let context: LayoutWidgetContext
    @PanelTheme private var theme

    var body: some View {
        let widget = context.widget
        let compact = context.size.height < 80 || widget.display == .compact
        let primary = summary.primaryValue(metric: widget.metric ?? widget.source.scope)
        LayoutWidgetBlock(context: context, detail: summary.detail) { ink in
            if compact {
                HStack(spacing: 6) {
                    Text(primary).font(theme.font(13, .bold)).themeDigits(theme).lineLimit(1)
                    Spacer(minLength: 0)
                    Text(summary.secondaryLine).font(theme.font(10)).opacity(0.75).lineLimit(1)
                }
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .lastTextBaseline, spacing: 6) {
                        Text(primary)
                            .font(theme.font(summary.isConnected && summary.totalCount > 0 ? 24 : 18, .display))
                            .themeDigits(theme)
                            .lineLimit(1)
                            .minimumScaleFactor(0.65)
                        if summary.isConnected, summary.totalCount > 0, context.size.width >= 150 {
                            Text("active").font(theme.font(11)).opacity(0.75).lineLimit(1)
                        }
                    }
                    if let fraction = summary.fraction, context.size.height >= 85,
                       widget.display == .automatic || widget.display == .bar {
                        RemainingBar(fraction: fraction, ink: ink)
                    }
                    Text(summary.secondaryLine)
                        .font(theme.font(10.5))
                        .opacity(0.75)
                        .lineLimit(2)
                    if context.size.height >= 120, let strategy = summary.routingStrategy, summary.isConnected {
                        Text("Routing: \(strategy)")
                            .font(theme.font(10))
                            .opacity(0.65)
                            .lineLimit(1)
                    }
                }
            }
        }
        .environment(\.blockLevel, summary.fraction)
    }
}
