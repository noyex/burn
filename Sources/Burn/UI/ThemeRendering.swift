import SwiftUI

// MARK: - Scope identifiers

/// Screens of the panel. Theme files target them under `overrides.screens`.
extension ThemeScreenID {
    static let usage: ThemeScreenID = "usage"
    static let dashboard: ThemeScreenID = "dashboard"
    static let system: ThemeScreenID = "system"
    static let shelf: ThemeScreenID = "shelf"
    static let settings: ThemeScreenID = "settings"

    /// The screens Burn renders today, for the editor's scope picker.
    static let panel: [ThemeScreenID] = [.usage, .dashboard, .system, .shelf]
}

/// Kinds of blocks. Theme files target them under `overrides.widget-types`.
extension ThemeWidgetTypeID {
    static let providerCard: ThemeWidgetTypeID = "provider-card"
    static let spend: ThemeWidgetTypeID = "spend"
    static let readings: ThemeWidgetTypeID = "system-stat"
    static let notice: ThemeWidgetTypeID = "notice"

    static let panel: [ThemeWidgetTypeID] = [.providerCard, .spend, .readings, .notice]
}

extension ThemeWidgetInstanceID {
    /// The provider's card. A layout grid gives its own cells their own ids instead.
    static func provider(_ provider: ProviderID) -> ThemeWidgetInstanceID { ThemeWidgetInstanceID(provider.rawValue) }
}

extension ThemeScope {
    var title: String {
        switch self {
        case .global: "Everything"
        case let .screen(id): id.rawValue.capitalized
        case let .widgetType(id): id.rawValue.replacingOccurrences(of: "-", with: " ").capitalized
        case let .widgetInstance(id): ProviderID(rawValue: id.rawValue)?.name ?? id.rawValue
        }
    }

    /// The context a block in only this scope resolves with, for showing inherited values.
    var context: ThemeScopeContext {
        switch self {
        case .global: .global
        case let .screen(id): ThemeScopeContext(screen: id)
        case let .widgetType(id): ThemeScopeContext(widgetType: id)
        case let .widgetInstance(id): ThemeScopeContext(widgetInstance: id)
        }
    }
}

/// A scope Theme Studio offers in its picker. Whatever draws blocks with its own stable ids (a
/// layout grid's cells, say) registers them with `ThemeStore.registerScopes(_:from:)`, tagging
/// each block with the same ids through `themeScope(_:)` or `themeWidget(_:instance:)`.
struct ThemeStudioScope: Hashable, Identifiable {
    var scope: ThemeScope
    /// What the picker calls it, e.g. "Claude, top left".
    var title: String
    var id: ThemeScope { scope }
}

// MARK: - Meters

/// How full something is, drawn the way the theme's `meters` section says.
struct ThemedMeter: View {
    let fraction: Double
    let ink: Color
    /// The height this meter had before themes could set one, kept while the theme doesn't.
    let legacyThickness: CGFloat

    @PanelTheme private var theme

    private var meters: ThemeMeters { theme.style.meters }
    private var value: Double { min(max(fraction, 0), 1) }
    private var thickness: CGFloat {
        theme.origins.meters.thickness == .builtIn ? legacyThickness : meters.thickness
    }
    private var fill: Color { meters.fill.map(theme.paint) ?? ink }
    private var track: Color {
        let base = meters.track.map(theme.paint) ?? ink
        // The bar always had a 0.2 track; only a theme's own opacity changes it.
        return base.opacity(theme.origins.meters.trackOpacity == .builtIn ? 0.2 : meters.trackOpacity)
    }
    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: min(meters.radius, thickness / 2), style: .continuous)
    }

    var body: some View {
        Group {
            switch meters.style {
            case .bar: bar
            case .segmented: segmented
            case .ring: ring
            case .minimal: minimal
            }
        }
        .animation(theme.animation(0.3, spring: true), value: fraction)
        .accessibilityHidden(true)
    }

    private var bar: some View {
        GeometryReader { geo in
            shape.fill(track)
                .overlay(alignment: .leading) { shape.fill(fill).frame(width: geo.size.width * value) }
        }
        .frame(height: thickness)
    }

    private var segmented: some View {
        let count = 10
        let lit = Int((value * Double(count)).rounded())
        return HStack(spacing: max(1, thickness / 3)) {
            ForEach(0..<count, id: \.self) { i in
                shape.fill(i < lit ? fill : track)
            }
        }
        .frame(height: thickness)
    }

    /// A ring on the leading edge with the bar's height budget, so rows keep their rhythm.
    private var ring: some View {
        let size = max(thickness * 3, 14)
        return HStack {
            ZStack {
                Circle().stroke(track, lineWidth: thickness / 1.5)
                Circle().trim(from: 0, to: value)
                    .stroke(fill, style: StrokeStyle(lineWidth: thickness / 1.5, lineCap: meters.radius > 0 ? .round : .butt))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: size, height: size)
            Spacer(minLength: 0)
        }
    }

    private var minimal: some View {
        GeometryReader { geo in
            Rectangle().fill(track).frame(height: 1)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .overlay(alignment: .bottomLeading) {
                    Rectangle().fill(fill).frame(width: geo.size.width * value, height: max(1, thickness / 2))
                }
        }
        .frame(height: max(2, thickness / 2))
    }
}

// MARK: - Charts

/// The usage chart as a line, an area or a spark line. Bars stay in `SpendBars`.
struct ThemedLineChart: View {
    let values: [Double]
    let ink: Color
    let style: ThemeMeters.ChartStyle
    let thickness: CGFloat

    var body: some View {
        GeometryReader { geo in
            let points = points(in: geo.size)
            ZStack {
                if style == .area, let first = points.first, let last = points.last {
                    Path { p in
                        p.move(to: CGPoint(x: first.x, y: geo.size.height))
                        points.forEach { p.addLine(to: $0) }
                        p.addLine(to: CGPoint(x: last.x, y: geo.size.height))
                        p.closeSubpath()
                    }
                    .fill(LinearGradient(colors: [ink.opacity(0.35), ink.opacity(0.04)], startPoint: .top, endPoint: .bottom))
                }
                Path { p in
                    guard let first = points.first else { return }
                    p.move(to: first)
                    points.dropFirst().forEach { p.addLine(to: $0) }
                }
                .stroke(ink, style: StrokeStyle(lineWidth: style == .spark ? 1 : thickness, lineCap: .round, lineJoin: .round))
                if style == .spark, let last = points.last {
                    Circle().fill(ink).frame(width: 4, height: 4).position(last)
                }
            }
        }
    }

    private func points(in size: CGSize) -> [CGPoint] {
        guard !values.isEmpty else { return [] }
        let peak = max(values.max() ?? 0, .leastNonzeroMagnitude)
        let step = values.count > 1 ? size.width / CGFloat(values.count - 1) : 0
        let inset = thickness / 2
        return values.enumerated().map { i, v in
            CGPoint(x: CGFloat(i) * step, y: inset + (size.height - inset * 2) * (1 - v / peak))
        }
    }
}

// MARK: - Numbers

extension Text {
    /// Tabular digits unless the theme turned them off.
    func themeDigits(_ theme: Theme) -> Text {
        theme.style.typography.tabularNumbers ? monospacedDigit() : self
    }
}
