import AppKit
import Foundation

/// Option keys the editor writes into `LayoutWidget.options`. The portable format stores them as
/// plain strings and bools, so the Windows panel can read the same keys later.
enum LayoutOptionKey {
    static let icon = "icon"
    static let metric = "metric"
    static let display = "display"
    static let click = "click"
    static let hideTitle = "hideTitle"
}

/// Block fill a widget can take, stored as `themeRef.surfaceToken`. Each one is a theme token, so
/// a user's theme file restyles it (color, gradient, image or pattern) like any other block.
enum LayoutStyleToken: String, CaseIterable, Identifiable, Sendable {
    case neutral, surface, accent, coral, mono, lavender, sky

    var id: String { rawValue }

    var title: String {
        switch self {
        case .neutral: "Neutral"
        case .surface: "Surface"
        case .accent: "Accent"
        case .coral: "Coral"
        case .mono: "Mono"
        case .lavender: "Lavender"
        case .sky: "Sky"
        }
    }

    var fill: ThemeToken {
        switch self {
        case .neutral: .neutral
        case .surface: .surface
        case .accent: .accent
        case .coral: .coral
        case .mono: .mono
        case .lavender: .lavender
        case .sky: .sky
        }
    }

    var ink: ThemeToken {
        switch self {
        case .neutral, .surface: .text
        case .accent: .accentInk
        case .coral: .coralInk
        case .mono: .monoInk
        case .lavender: .lavenderInk
        case .sky: .skyInk
        }
    }

    /// Unknown or missing tokens fall back to the neutral block, the built-in look.
    init(surfaceToken: String?) {
        self = surfaceToken.flatMap(LayoutStyleToken.init(rawValue:)) ?? .neutral
    }
}

/// How a widget presents its metric. `automatic` lets the renderer pick by size.
enum LayoutDisplayStyle: String, CaseIterable, Identifiable, Sendable {
    case automatic, number, bar, ring, chart, compact

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: "Auto"
        case .number: "Number"
        case .bar: "Bar"
        case .ring: "Ring"
        case .chart: "Chart"
        case .compact: "Row"
        }
    }

    var symbol: String {
        switch self {
        case .automatic: "wand.and.stars"
        case .number: "textformat.123"
        case .bar: "chart.bar.fill"
        case .ring: "circle.dashed"
        case .chart: "chart.xyaxis.line"
        case .compact: "rectangle.compress.vertical"
        }
    }
}

/// What clicking a widget does outside edit mode. A closed set: the host decides how to carry each
/// one out, and nothing here can name a program or a shell command.
enum LayoutClickAction: Hashable, Sendable {
    case none
    /// Switch the panel to another screen of the same profile.
    case openScreen(String)
    /// Open an `https` page in the browser.
    case openLink(URL)
    /// Refresh the widget's data source.
    case refresh
    /// Copy the widget's main value.
    case copyValue
    /// Ask the host to show more about the widget's source.
    case showDetails

    /// Accepts only `https` links with a host; anything else reads as `.none`.
    static func safeLink(_ string: String) -> URL? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil
        else { return nil }
        return url
    }

    init(stored: String?) {
        guard let stored else { self = .none; return }
        switch stored {
        case "refresh": self = .refresh
        case "copy": self = .copyValue
        case "details": self = .showDetails
        default:
            if stored.hasPrefix("screen:") {
                let id = String(stored.dropFirst("screen:".count))
                self = id.isEmpty ? .none : .openScreen(id)
            } else if stored.hasPrefix("link:"), let url = Self.safeLink(String(stored.dropFirst("link:".count))) {
                self = .openLink(url)
            } else {
                self = .none
            }
        }
    }

    var stored: String? {
        switch self {
        case .none: nil
        case let .openScreen(id): "screen:\(id)"
        case let .openLink(url): "link:\(url.absoluteString)"
        case .refresh: "refresh"
        case .copyValue: "copy"
        case .showDetails: "details"
        }
    }

    var kind: Kind {
        switch self {
        case .none: .none
        case .openScreen: .openScreen
        case .openLink: .openLink
        case .refresh: .refresh
        case .copyValue: .copyValue
        case .showDetails: .showDetails
        }
    }

    enum Kind: String, CaseIterable, Identifiable, Sendable {
        case none, showDetails, openScreen, openLink, refresh, copyValue
        var id: String { rawValue }
        var title: String {
            switch self {
            case .none: "Nothing"
            case .showDetails: "Show details"
            case .openScreen: "Open a screen"
            case .openLink: "Open a web page"
            case .refresh: "Refresh"
            case .copyValue: "Copy value"
            }
        }
    }
}

/// Typed read and write access to a widget's editor options.
extension LayoutWidget {
    var style: LayoutStyleToken { LayoutStyleToken(surfaceToken: themeRef?.surfaceToken) }

    var iconSymbol: String? { stringOption(LayoutOptionKey.icon) }
    var metric: String? { stringOption(LayoutOptionKey.metric) }
    var display: LayoutDisplayStyle {
        stringOption(LayoutOptionKey.display).flatMap(LayoutDisplayStyle.init(rawValue:)) ?? .automatic
    }
    var clickAction: LayoutClickAction { LayoutClickAction(stored: stringOption(LayoutOptionKey.click)) }
    var showsTitle: Bool {
        if case .bool(true) = options?[LayoutOptionKey.hideTitle] { return false }
        return true
    }

    /// Title shown on the widget: the user's own, else the catalog's name for its source.
    func displayTitle(catalog: LayoutWidgetCatalog) -> String {
        if let title, !title.trimmingCharacters(in: .whitespaces).isEmpty { return title }
        return catalog.sourceTitle(source) ?? catalog.kindTitle(kind)
    }

    /// Symbol shown next to the title: the user's pick when it exists on this Mac, else the catalog's.
    func displaySymbol(catalog: LayoutWidgetCatalog) -> String {
        if let symbol = iconSymbol, NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil {
            return symbol
        }
        return catalog.sourceSymbol(source) ?? catalog.kindSymbol(kind)
    }

    func stringOption(_ key: String) -> String? {
        if case let .string(value) = options?[key], !value.isEmpty { return value }
        return nil
    }

    /// Sets or clears one option; an empty dictionary is stored as `nil` to keep files small.
    mutating func setOption(_ key: String, _ value: LayoutOptionValue?) {
        var next = options ?? [:]
        next[key] = value
        options = next.isEmpty ? nil : next
    }

    mutating func setStyle(_ style: LayoutStyleToken?) {
        var ref = themeRef ?? LayoutThemeReference()
        ref.surfaceToken = style?.rawValue
        themeRef = ref.isEmpty ? nil : ref
    }

    mutating func setClickAction(_ action: LayoutClickAction) {
        setOption(LayoutOptionKey.click, action.stored.map(LayoutOptionValue.string))
    }
}

/// SF Symbols offered in the icon picker, grouped loosely by meaning.
enum LayoutIconLibrary {
    static let symbols: [String] = [
        "flame.fill", "bolt.fill", "sparkles", "star.fill", "heart.fill", "leaf.fill",
        "gauge.with.dots.needle.50percent", "chart.bar.fill", "chart.pie.fill", "chart.xyaxis.line",
        "percent", "dollarsign.circle.fill", "creditcard.fill", "banknote.fill",
        "cpu", "memorychip", "internaldrive", "thermometer.medium", "battery.75percent", "wifi",
        "person.fill", "person.2.fill", "building.2.fill", "briefcase.fill", "house.fill",
        "terminal.fill", "chevron.left.forwardslash.chevron.right", "hammer.fill", "wrench.and.screwdriver.fill",
        "network", "server.rack", "cloud.fill", "lock.fill", "key.fill", "shield.fill",
        "photo.stack", "camera.fill", "doc.fill", "folder.fill", "tray.full.fill",
        "clock.fill", "timer", "calendar", "bell.fill", "flag.fill", "bookmark.fill",
        "square.grid.2x2.fill", "rectangle.3.group.fill", "circle.hexagongrid.fill", "moon.fill", "sun.max.fill",
    ]
}
