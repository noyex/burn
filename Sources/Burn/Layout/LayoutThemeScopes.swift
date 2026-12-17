import SwiftUI

/// Theme scopes of layout screens and widgets, the same ids Windows uses
/// (`windows/ui/src/lib/panelHost/scopes.ts`), so one theme file styles both panels alike.
///
/// Every screen and widget scopes by its own stable layout id. Screens and widgets converted from
/// the classic panel also read the id the classic panel used (`dashboard`, `claude`, `spend`) as a
/// fallback, so existing theme files keep working. Duplicates and new widgets get fresh ids and no
/// fallback: styling a copy never changes the original.
extension LayoutScreen {
    var themeScope: ThemeScopeContext {
        let fallback: ThemeScreenID? = switch id {
        case "screen-dashboard": .dashboard
        case "screen-usage": .usage
        case "screen-system": .system
        case "screen-shelf": .shelf
        default: nil
        }
        return ThemeScopeContext(screen: ThemeScreenID(id), screenFallback: fallback)
    }
}

extension LayoutWidgetKind {
    /// The `widget-types` id, with the camel-case kind name as the fallback, as on Windows. The
    /// classic Mac panel called readings `system-stat`, so those fall back to that name instead.
    var themeType: (id: ThemeWidgetTypeID, fallback: ThemeWidgetTypeID?) {
        switch self {
        case .providerCard, .providerTile: (.providerCard, ThemeWidgetTypeID(rawValue))
        case .spendSummary: (.spend, ThemeWidgetTypeID(rawValue))
        case .accountCard: ("account-card", ThemeWidgetTypeID(rawValue))
        case .accountGroupSummary: ("account-group", ThemeWidgetTypeID(rawValue))
        case .usageBreakdown: ("usage-breakdown", ThemeWidgetTypeID(rawValue))
        case .resourceMetric, .resourceOverview: ("system", .readings)
        case .proxyStatus: ("proxy", ThemeWidgetTypeID(rawValue))
        case .toolLauncher: ("tool-launcher", ThemeWidgetTypeID(rawValue))
        case .shelfPreview: ("shelf-preview", ThemeWidgetTypeID(rawValue))
        case .custom: ("custom", nil)
        }
    }

    /// What Theme Studio calls every widget of this kind.
    static let themeTypeTitles: [(ThemeWidgetTypeID, String)] = [
        (.providerCard, "Provider cards"), ("account-group", "Account groups"), ("account-card", "Account tiles"),
        (.spend, "Spend summary"), ("usage-breakdown", "Usage breakdown"), ("system", "System tiles"),
        ("proxy", "Proxy status"), ("tool-launcher", "Quick actions"), ("shelf-preview", "Shelf preview"),
        ("custom", "Custom tiles"),
    ]
}

extension LayoutWidget {
    /// The classic id a converted widget keeps reading; nil for copies and new widgets.
    var themeInstanceFallback: ThemeWidgetInstanceID? {
        switch source.domain {
        case .provider where ProviderID(rawValue: source.targetId) != nil:
            let converted = ["w-usage-provider-\(source.targetId)", "w-dashboard-provider-\(source.targetId)"]
            return converted.contains(id) ? ThemeWidgetInstanceID(source.targetId) : nil
        case .spend where id == "w-usage-spend":
            return "spend"
        default:
            return nil
        }
    }

    func themeScope(on screen: LayoutScreen) -> ThemeScopeContext {
        var context = screen.themeScope
        let type = kind.themeType
        context.widgetType = type.id
        context.widgetTypeFallback = type.fallback
        context.widgetInstance = ThemeWidgetInstanceID(id)
        context.widgetInstanceFallback = themeInstanceFallback
        return context
    }
}

extension LayoutEditorModel {
    /// The screen to show for what Theme Studio edits: the screen itself, or the screen holding
    /// the widget. Nil when the scope isn't on this profile, so the preview keeps the current one.
    func screen(for scope: ThemeScope?) -> LayoutScreen? {
        switch scope {
        case let .screen(id)?:
            return profile.screens.first { $0.themeScope.screen == id }
                ?? profile.screens.first { $0.themeScope.screenFallback == id }
        case let .widgetInstance(id)?:
            return profile.screens.first { $0.widgets.contains { ThemeWidgetInstanceID($0.id) == id } }
                ?? profile.screens.first { $0.widgets.contains { $0.themeInstanceFallback == id } }
        case let .widgetType(type)?:
            if screen.widgets.contains(where: { !$0.hidden && $0.kind.themeType.id == type }) { return nil }
            return profile.screens.first { $0.widgets.contains { !$0.hidden && $0.kind.themeType.id == type } }
                ?? profile.screens.first { $0.widgets.contains { $0.kind.themeType.id == type } }
        case .global?, nil:
            return nil
        }
    }

    /// Screens and widgets of the shown profile for Theme Studio's picker, named the way the user
    /// knows them: "Codex team (Dashboard)", with "#2" on a second widget of the same name.
    var themeStudioScopes: [ThemeStudioScope] {
        var scopes: [ThemeStudioScope] = []
        for screen in profile.screens {
            scopes.append(ThemeStudioScope(scope: .screen(ThemeScreenID(screen.id)), title: screen.name + " screen"))
        }
        let present = Set(profile.screens.flatMap { $0.widgets.map { $0.kind.themeType.id } })
        for (type, title) in LayoutWidgetKind.themeTypeTitles where present.contains(type) {
            scopes.append(ThemeStudioScope(scope: .widgetType(type), title: title))
        }
        for screen in profile.screens {
            var counts: [String: Int] = [:]
            for widget in screen.widgets {
                let base = widget.displayTitle(catalog: catalog)
                counts[base, default: 0] += 1
                let count = counts[base] ?? 1
                let name = count > 1 ? "\(base) #\(count)" : base
                let place = widget.hidden ? "\(screen.name), hidden" : screen.name
                scopes.append(ThemeStudioScope(scope: .widgetInstance(ThemeWidgetInstanceID(widget.id)),
                                               title: "\(name) (\(place))"))
            }
        }
        return scopes
    }
}

extension LayoutThemeAppearance {
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

extension ThemeStore {
    /// Resolves a layout profile's optional theme override, or nil when it follows the app theme.
    func presentation(for themeRef: LayoutThemeReference?) -> ThemePresentation? {
        guard let raw = themeRef?.themeId?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if raw.caseInsensitiveCompare("default") == .orderedSame {
            return ThemePresentation(look: .standard)
        }
        if let entry = available.first(where: { $0.id.caseInsensitiveCompare(raw) == .orderedSame }) {
            return ThemePresentation(look: entry.look, directory: Self.file(for: entry.id).deletingLastPathComponent())
        }
        return nil
    }
}
