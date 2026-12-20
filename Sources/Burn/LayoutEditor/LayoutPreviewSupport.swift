import SwiftUI

/// Made-up readings for the standalone preview and snapshot tests. Deterministic, so screenshots
/// are stable, and never read from the user's accounts or files.
struct LayoutPreviewData: Sendable {
    struct Window: Sendable {
        let label: String
        let left: Int
        let reset: String
    }

    var plans: [String: String] = ["claude": "Max", "codex": "Pro", "cursor": "Pro", "antigravity": "Ultra"]
    var windows: [String: [Window]] = [
        "claude": [.init(label: "5h", left: 62, reset: "2h 10m"), .init(label: "Week", left: 81, reset: "Thu")],
        "codex": [.init(label: "5h", left: 34, reset: "48m"), .init(label: "Week", left: 70, reset: "Mon")],
        "cursor": [.init(label: "Month", left: 55, reset: "12 days"), .init(label: "Auto", left: 90, reset: "12 days")],
        "antigravity": [.init(label: "Gemini", left: 12, reset: "3h"), .init(label: "Claude", left: 64, reset: "3h")],
    ]
    var spendToday = 18.40
    var spendWeek = 96.75
    var spendBars: [Double] = [0.3, 0.55, 0.42, 0.8, 0.62, 0.95, 0.5, 0.7, 0.36, 0.88, 0.6, 0.74]
    var models: [(String, Double)] = [("Opus", 0.62), ("Sonnet", 0.24), ("GPT-5", 0.09), ("Gemini", 0.05)]
    var system: [String: Int] = ["cpu": 23, "memory": 68, "disk": 41]

    static let standard = LayoutPreviewData()

    func windows(for source: LayoutSourceRef) -> [Window] {
        let provider = source.domain == .account ? source.targetId.split(separator: "-").first.map(String.init) ?? "" : source.targetId
        return windows[provider] ?? windows["claude"] ?? []
    }
}

/// Renders any widget from `LayoutPreviewData` in Burn's look. The preview and tests use it; the
/// app's integration renders real data instead and can fall back to this for unknown kinds.
struct LayoutPreviewWidget: View {
    let context: LayoutWidgetContext
    var data: LayoutPreviewData = .standard

    var body: some View {
        let widget = context.widget
        switch widget.kind {
        case .providerCard, .providerTile, .accountCard, .accountGroupSummary:
            limits
        case .spendSummary:
            LayoutWidgetBlock(context: context) { ink in spend(ink) }
        case .usageBreakdown:
            LayoutWidgetBlock(context: context, detail: "Tokens") { ink in breakdown(ink) }
        case .resourceMetric:
            LayoutWidgetBlock(context: context) { ink in reading(ink, value: data.system[widget.source.targetId] ?? 50) }
        case .resourceOverview:
            LayoutWidgetBlock(context: context) { ink in overview(ink) }
        case .proxyStatus:
            LayoutWidgetBlock(context: context) { ink in proxy(ink) }
        case .toolLauncher:
            launcher
        case .shelfPreview:
            LayoutWidgetBlock(context: context) { ink in shelf(ink) }
        case .custom:
            LayoutWidgetBlock(context: context) { _ in EmptyView() }
        }
    }

    // MARK: Limits

    private var limits: some View {
        let windows = data.windows(for: context.widget.source)
        let metric = context.widget.metric
        let primary = windows.first { $0.label.lowercased() == metric?.lowercased() } ?? windows.first
        let second = windows.first { $0.label != primary?.label }
        let plan = data.plans[context.widget.source.targetId]
        return LayoutWidgetBlock(context: context, detail: plan) { ink in
            if let primary {
                limitBody(primary: primary, second: second, ink: ink)
            }
        }
    }

    @ViewBuilder
    private func limitBody(primary: LayoutPreviewData.Window, second: LayoutPreviewData.Window?, ink: Color) -> some View {
        let style = resolvedStyle
        switch style {
        case .ring:
            HStack(spacing: 10) {
                LayoutRing(fraction: Double(primary.left) / 100, ink: ink)
                    .frame(width: ringSize, height: ringSize)
                    .overlay { Text("\(primary.left)").font(.brand(ringSize * 0.32, .bold)).monospacedDigit() }
                if context.size.width >= 150 {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(primary.label).font(.brand(12, .bold))
                        Text(primary.reset).font(.brand(11)).opacity(0.75)
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        case .bar, .compact:
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(primary.label).font(.brand(11)).opacity(0.75)
                    Spacer(minLength: 4)
                    Text("\(primary.left)% left").font(.brand(12, .bold)).monospacedDigit()
                }
                RemainingBar(fraction: Double(primary.left) / 100, ink: ink)
                if style == .bar, context.rows >= 2, let second {
                    HStack {
                        Text(second.label).font(.brand(11)).opacity(0.75)
                        Spacer(minLength: 4)
                        Text("\(second.left)%").font(.brand(11, .bold)).monospacedDigit()
                    }
                    .padding(.top, 2)
                    RemainingBar(fraction: Double(second.left) / 100, ink: ink)
                }
            }
        default:
            VStack(alignment: .leading, spacing: 2) {
                BigPercent(value: primary.left, size: context.sizeClass == .large ? 34 : 28, color: ink)
                caption(primary)
                Spacer(minLength: 0)
                if let second, context.rows >= 2 {
                    HStack(spacing: 4) {
                        Text(second.label).opacity(0.75)
                        Spacer(minLength: 4)
                        Text("\(second.left)%").font(.brand(11, .bold)).monospacedDigit()
                    }
                    .font(.brand(11))
                    RemainingBar(fraction: Double(second.left) / 100, ink: ink).padding(.top, 2)
                }
            }
        }
    }

    private var ringSize: CGFloat { min(max(context.size.height - 50, 28), 56) }

    private func caption(_ window: LayoutPreviewData.Window) -> some View {
        Text("\(window.label) · resets in \(window.reset)").font(.brand(11)).opacity(0.75).lineLimit(1)
            .minimumScaleFactor(0.85)
    }

    /// Automatic picks by size: a row when there is one row, the big number otherwise.
    private var resolvedStyle: LayoutDisplayStyle {
        let style = context.widget.display
        if style == .automatic { return context.rows <= 1 ? .compact : .number }
        if context.rows <= 1, style != .compact { return .compact }
        return style
    }

    // MARK: Spend and usage

    @ViewBuilder
    private func spend(_ ink: Color) -> some View {
        let period = (context.widget.metric ?? context.widget.source.scope).flatMap(Period.init(rawValue:)) ?? .today
        let value = switch period {
        case .today: data.spendToday
        case .week: data.spendWeek
        case .month: 312.1
        case .all: 1204.5
        }
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                Text(value.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US")))).font(.brand(context.sizeClass == .small ? 18 : 26, .display))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(period.title).font(.brand(11)).opacity(0.75)
            }
            if context.widget.display == .automatic || context.widget.display == .chart, context.size.width > 220 {
                bars(ink).frame(maxWidth: .infinity)
            }
        }
    }

    private func bars(_ ink: Color) -> some View {
        GeometryReader { geo in
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(Array(data.spendBars.enumerated()), id: \.offset) { _, value in
                    Bento.smallShape.fill(ink.opacity(0.85))
                        .frame(height: max(geo.size.height * value, 3))
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .frame(minHeight: 24)
        .accessibilityHidden(true)
    }

    private func breakdown(_ ink: Color) -> some View {
        let rows = context.rows >= 3 ? data.models : Array(data.models.prefix(2))
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(rows, id: \.0) { name, share in
                HStack(spacing: 8) {
                    Text(name).font(.brand(11)).frame(width: 52, alignment: .leading).lineLimit(1)
                    RemainingBar(fraction: share, ink: ink)
                    Text("\(Int(share * 100))%").font(.brand(11, .bold)).monospacedDigit().frame(width: 32, alignment: .trailing)
                }
            }
        }
    }

    // MARK: System

    @ViewBuilder
    private func reading(_ ink: Color, value: Int) -> some View {
        switch resolvedStyle {
        case .ring:
            LayoutRing(fraction: Double(value) / 100, ink: ink)
                .frame(width: ringSize, height: ringSize)
                .overlay { Text("\(value)").font(.brand(ringSize * 0.32, .bold)).monospacedDigit() }
        case .bar, .compact:
            VStack(alignment: .leading, spacing: 4) {
                Text("\(value)% used").font(.brand(12, .bold)).monospacedDigit()
                RemainingBar(fraction: Double(value) / 100, ink: ink)
            }
        default:
            VStack(alignment: .leading, spacing: 2) {
                BigPercent(value: value, size: context.sizeClass == .small ? 20 : 26, color: ink)
                Text("used").font(.brand(11)).opacity(0.75)
            }
        }
    }

    private func overview(_ ink: Color) -> some View {
        HStack(spacing: 12) {
            ForEach(["cpu", "memory", "disk"], id: \.self) { stat in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(stat == "cpu" ? "CPU" : stat.capitalized).font(.brand(11)).opacity(0.75)
                        Spacer(minLength: 2)
                        Text("\(data.system[stat] ?? 0)%").font(.brand(11, .bold)).monospacedDigit()
                    }
                    RemainingBar(fraction: Double(data.system[stat] ?? 0) / 100, ink: ink)
                }
            }
        }
    }

    // MARK: Other

    private func proxy(_ ink: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(ink).frame(width: 7, height: 7)
            Text("Running").font(.brand(12, .bold))
            Text("3 accounts").font(.brand(11)).opacity(0.7)
        }
    }

    private var launcher: some View {
        LayoutWidgetBlock(context: context) { _ in
            Text("Click to run").font(.brand(11)).opacity(0.6)
        }
    }

    private func shelf(_ ink: Color) -> some View {
        let count = context.size.width > 200 ? 4 : 2
        return HStack(spacing: 4) {
            ForEach(0..<count, id: \.self) { index in
                Bento.smallShape.fill(ink.opacity(0.12 + Double(index) * 0.05))
                    .overlay { Image(systemName: "photo").font(.system(size: 11)).opacity(0.5) }
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Standalone preview

/// A ready document with every kind of widget across two profiles, for the preview and tests.
enum LayoutPreviewFixtures {
    static var document: LayoutDocument {
        var doc = LegacyLayoutConverter.defaultDocument(platform: .macos)
        let catalog = LayoutWidgetCatalog.standard()
        let profileId = doc.activeProfileId
        // A custom screen showing groups, styles, display options and a click action.
        let studio = LayoutScreen(id: "screen-studio", name: "Studio", kind: .grid, icon: "sparkles")
        doc = (try? LayoutEngine.addScreen(to: doc, profileId: profileId, screen: studio)) ?? doc
        for (id, x, y) in [("spend-today", 0, 0), ("provider-tile-claude", 0, 2), ("provider-tile-codex", 6, 2),
                           ("system-cpu", 0, 4), ("system-memory", 4, 4), ("system-disk", 8, 4), ("note", 0, 6)] {
            guard let item = catalog.items.first(where: { $0.id == id }),
                  let result = try? LayoutEditorOps.addItem(item, to: doc, profileId: profileId, screenId: studio.id,
                                                            at: (x, y)) else { continue }
            doc = result.document
        }
        let widgets = doc.profiles.first { $0.id == profileId }?.screens.first { $0.id == studio.id }?.widgets ?? []
        if let codex = widgets.first(where: { $0.source.targetId == "codex" }) {
            doc = (try? LayoutEngine.updateWidget(in: doc, profileId: profileId, screenId: studio.id, widgetId: codex.id) {
                $0.setOption(LayoutOptionKey.display, .string(LayoutDisplayStyle.ring.rawValue))
                $0.setClickAction(.openScreen("screen-usage"))
            }) ?? doc
        }
        let system = widgets.filter { $0.source.domain == .system }.map(\.id)
        if !system.isEmpty {
            doc = (try? LayoutEngine.groupWidgets(in: doc, profileId: profileId, screenId: studio.id,
                                                  widgetIds: system, name: "Mac").document) ?? doc
        }
        if let note = widgets.first(where: { $0.kind == .custom }) {
            doc = (try? LayoutEngine.updateWidget(in: doc, profileId: profileId, screenId: studio.id, widgetId: note.id) {
                $0.title = "Ship by Friday"
                $0.setOption(LayoutOptionKey.icon, .string("flag.fill"))
                $0.setStyle(.lavender)
            }) ?? doc
        }
        doc = (try? LayoutEditorOps.addProfile(to: doc, name: "Focus", template: .blank, basedOn: profileId).document) ?? doc
        doc = (try? LayoutEngine.setActiveProfile(in: doc, profileId: profileId)) ?? doc
        return LayoutEngine.normalize(doc)
    }

    @MainActor
    static func model(editing: Bool = false, screen: String? = nil) -> LayoutEditorModel {
        let model = LayoutEditorModel(document: document)
        if let screen { model.showScreen(screen) }
        if editing { model.beginEditing() }
        return model
    }
}

/// The workspace on synthetic data in a panel-sized frame, for previews and screenshots.
struct LayoutEditorPreviewHost: View {
    let model: LayoutEditorModel
    /// Content width; defaults to the profile's panel width.
    var width: CGFloat?
    var data: LayoutPreviewData = .standard

    @Environment(\.colorScheme) private var scheme
    @PanelTheme private var panelTheme

    var body: some View {
        LayoutWorkspaceView(model: model) { context in
            LayoutPreviewWidget(context: context, data: data)
        } shelf: { semantics in
            LayoutShelfPlaceholder(semantics: semantics)
        }
        .padding(14)
        .frame(width: (width ?? model.panelWidth) + 28, alignment: .top)
        .background(panelTheme.base)
        .hoverTipHost()
    }
}

#Preview("Viewing") {
    LayoutEditorPreviewHost(model: LayoutPreviewFixtures.model(screen: "screen-studio"))
}

#Preview("Editing") {
    LayoutEditorPreviewHost(model: LayoutPreviewFixtures.model(editing: true, screen: "screen-studio"))
}

#Preview("Library") {
    let model = LayoutPreviewFixtures.model(editing: true, screen: "screen-studio")
    model.sheet = .library
    return LayoutEditorPreviewHost(model: model)
}
