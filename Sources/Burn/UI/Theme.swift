import AppKit
import CoreText
import SwiftUI

/// Colors of the bento look: a warm base, neutral blocks, and one solid block per provider.
/// Every value comes from the active theme (`ThemeStore`), which lays the user's file over the
/// built-in defaults in `ThemeToken`. Views never write a color literal: add a token instead.
@MainActor
struct Theme {
    let scheme: ColorScheme
    let style: ResolvedTheme
    let origins: ThemeValueOrigins
    let presentation: ThemePresentation?
    let reduceMotion: Bool

    private static var cachedRevision: UInt64 = .max
    private static var cachedResolutions: [ThemeScopeContext: ThemeResolution] = [:]

    init(_ scheme: ColorScheme, context: ThemeScopeContext = .global,
         presentation: ThemePresentation? = nil, reduceMotion: Bool = false) {
        self.scheme = scheme
        self.presentation = presentation
        self.reduceMotion = reduceMotion
        let resolution: ThemeResolution
        if let presentation {
            resolution = presentation.look.resolution(for: context)
        } else {
            let store = ThemeStore.shared
            let active = store.theme
            let rev = store.themeRevision
            if Self.cachedRevision != rev {
                Self.cachedRevision = rev
                Self.cachedResolutions.removeAll(keepingCapacity: true)
            }
            if let hit = Self.cachedResolutions[context] {
                resolution = hit
            } else {
                let computed = active.resolution(for: context)
                if Self.cachedResolutions.count > 128 { Self.cachedResolutions.removeAll(keepingCapacity: true) }
                Self.cachedResolutions[context] = computed
                resolution = computed
            }
        }
        style = resolution.theme
        origins = resolution.origins
    }

    private var dark: Bool { scheme == .dark }

    private func rgba(_ token: ThemeToken) -> RGBA {
        style.color(token, dark: dark) ?? RGBA(hex: 0x808080)
    }

    func color(_ token: ThemeToken) -> Color { Color(rgba(token)) }

    func paint(_ paint: BlockBackground.Paint) -> Color {
        switch paint {
        case let .color(rgba): Color(rgba)
        case let .token(token): color(token)
        }
    }

    /// What the theme draws on blocks filled with `slot`, if anything.
    func background(_ slot: ThemeToken) -> BlockBackground? { style.backgrounds[slot] }

    func image(_ name: String) -> NSImage? {
        ThemeStore.shared.image(name, presentation: presentation)
    }

    var gap: CGFloat { style.gap }
    var blockShape: RoundedRectangle { RoundedRectangle(cornerRadius: style.radius, style: .continuous) }
    var pill: RoundedRectangle { RoundedRectangle(cornerRadius: style.pill, style: style.pill >= 100 ? .circular : .continuous) }
    var smallShape: RoundedRectangle { RoundedRectangle(cornerRadius: min(style.radius, 8), style: .continuous) }

    func padding(_ legacy: CGFloat) -> CGFloat {
        if origins.spacing.padding != .builtIn { return style.spacing.padding }
        return legacy + densityOffset
    }

    func itemGap(_ legacy: CGFloat) -> CGFloat {
        if origins.spacing.itemGap != .builtIn { return style.spacing.itemGap }
        return max(0, legacy + densityOffset)
    }

    private var densityOffset: CGFloat {
        switch style.spacing.density {
        case .compact: -2
        case .comfortable: 0
        case .spacious: 4
        }
    }

    var motionEnabled: Bool {
        !(reduceMotion && style.motion.respectReduceMotion)
            && style.motion.preset != .none && style.motion.durationScale > 0
    }

    func animation(_ duration: Double, delay: Double = 0, spring: Bool = false) -> Animation? {
        guard motionEnabled else { return nil }
        let seconds = duration * style.motion.durationScale
        let animation: Animation = switch style.motion.preset {
        case .none, .standard: spring ? .snappy(duration: seconds) : .easeOut(duration: seconds)
        case .subtle: .easeOut(duration: seconds * 0.75)
        case .snappy: .snappy(duration: seconds * 0.8, extraBounce: 0)
        }
        return animation.delay(delay * style.motion.durationScale)
    }

    func font(_ size: CGFloat, _ font: BrandFont = .medium) -> Font {
        Font.brand(size, font, style: style)
    }

    var base: Color { color(.base) }
    var neutral: Color { color(.neutral) }
    var neutralHover: Color { color(.neutralHover) }
    /// Selected pill on a neutral track.
    var raised: Color { color(.raised) }
    var text: Color { color(.text) }
    var secondary: Color { color(.secondary) }
    /// Standalone chrome floating over the desktop: the footer, settings, the expand button.
    var surface: Color { color(.surface) }
    /// The tab switcher capsule and the icons on it.
    var switcher: Color { color(.switcher) }
    var switcherInk: Color { color(.switcherInk) }
    /// Edge that keeps dark blocks apart from a dark desktop.
    var hairline: Color { color(.hairline) }
    var shadow: Color { color(.shadow) }
    /// The spend block and other highlights.
    var accent: Color { color(.accent) }
    var accentInk: Color { color(.accentInk) }
    /// Selected shelf tiles; the system accent color unless the theme sets one.
    var selection: Color { style.color(.selection, dark: dark).map(Color.init) ?? .accentColor }
    /// Destructive actions.
    var danger: Color { color(.danger) }

    func fill(_ p: ProviderID) -> Color { fill(p.brandColor) }
    func ink(_ p: ProviderID) -> Color { ink(p.brandColor) }

    func fill(_ c: CardColor) -> Color { color(c.tokens.fill) }
    func ink(_ c: CardColor) -> Color { color(c.tokens.ink) }

    /// Alert text inside a pill filled with the block's ink, readable on light and dark ink alike.
    func alert(_ level: MenuBarImage.Level, on c: CardColor) -> Color {
        let lightInk = rgba(c.tokens.ink).isLight
        switch level {
        case .normal: return ink(c)
        case .warn: return color(lightInk ? .warnOnLight : .warnOnDark)
        case .full: return color(lightInk ? .fullOnLight : .fullOnDark)
        }
    }

    /// Color of a menu bar entry, for the menu bar's own appearance. System colors unless the theme sets one.
    static func menuBar(_ level: MenuBarImage.Level, tone: BarTone = .system, dark: Bool) -> NSColor {
        func themed(_ token: ThemeToken) -> NSColor? { ThemeStore.shared.theme.color(token, dark: dark).map(NSColor.init) }
        switch level {
        case .normal: return tone.token.flatMap(themed) ?? .labelColor
        case .warn: return themed(.menuBarWarn) ?? .systemOrange
        case .full: return themed(.menuBarFull) ?? .systemRed
        }
    }

    /// Popover background as an appearance-aware AppKit color, for the preview window.
    static let baseNSColor = NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return MainActor.assumeIsolated {
            NSColor(ThemeStore.shared.theme.color(.base, dark: dark) ?? RGBA(hex: 0x808080))
        }
    }

    // Marks drawn over screenshots. They have to read on any image, so themes don't set them.
    static let photoEdge = Color.white.opacity(0.12)
    static let photoScrim = Color.black.opacity(0.25)
    static let photoShadow = Color.black.opacity(0.3)
    static let onPhoto = Color.white
    /// Opaque side of a fade mask; only its alpha matters.
    static let mask = Color.black
    /// Nearly invisible fill that still catches clicks.
    static let hitArea = Color.black.opacity(0.001)
}

extension BarTone {
    /// The theme token an entry takes its color from; nil keeps the menu bar's own text color.
    var token: ThemeToken? {
        switch self {
        case .system: nil
        case .accent: .accent
        case .coral: .coral
        case .mono: .mono
        case .lavender: .lavender
        case .sky: .sky
        }
    }
}

/// Fill a provider card can take: the three brand colors and one extra.
enum CardColor: String, CaseIterable, Identifiable {
    case coral, mono, lavender, sky

    var id: String { rawValue }
    var title: String { rawValue.capitalized }

    var tokens: (fill: ThemeToken, ink: ThemeToken) {
        switch self {
        case .coral: (.coral, .coralInk)
        case .mono: (.mono, .monoInk)
        case .lavender: (.lavender, .lavenderInk)
        case .sky: (.sky, .skyInk)
        }
    }
}

extension ProviderID {
    var brandColor: CardColor {
        switch self {
        case .claude: .coral
        case .codex: .mono
        case .cursor: .lavender
        case .antigravity: .sky
        }
    }
}

extension Color {
    init(_ c: RGBA) { self.init(.sRGB, red: c.r, green: c.g, blue: c.b, opacity: c.a) }
}

extension NSColor {
    convenience init(_ c: RGBA) { self.init(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a) }
}

// MARK: - Fonts

/// Bricolage Grotesque, bundled in Burn.app/Contents/Resources/Fonts, unless the theme names
/// another family. Falls back to SF Pro when the fonts aren't there (e.g. a bare `swift run`).
enum BrandFont {
    case medium, bold, display

    fileprivate var postScriptName: String {
        switch self {
        case .medium: "BricolageGrotesque12pt-Medium"
        case .bold: "BricolageGrotesque12pt-Bold"
        case .display: "BricolageGrotesque96pt-ExtraBold"
        }
    }

    fileprivate var fallbackWeight: Font.Weight {
        switch self {
        case .medium: .medium
        case .bold: .bold
        case .display: .heavy
        }
    }

    @MainActor private static var available = false

    @MainActor
    static func register() {
        guard let dir = Bundle.main.resourceURL?.appendingPathComponent("Fonts"),
              let urls = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
                  .filter({ $0.pathExtension == "ttf" }),
              !urls.isEmpty else { return }
        // No handler: blocks until the fonts are registered.
        CTFontManagerRegisterFontURLs(urls as CFArray, .process, true, nil)
        available = NSFont(name: BrandFont.display.postScriptName, size: 12) != nil
    }

    @MainActor
    fileprivate static var isAvailable: Bool { available }
}

extension Font {
    @MainActor
    static func brand(_ size: CGFloat, _ font: BrandFont = .medium) -> Font {
        brand(size, font, style: ThemeStore.shared.theme)
    }

    @MainActor
    fileprivate static func brand(_ size: CGFloat, _ font: BrandFont, style: ResolvedTheme) -> Font {
        let typography = style.typography
        let size = size * typography.scale * (font == .display ? typography.displayScale : 1)
        let weight: Font.Weight = switch font {
        case .bold: .bold
        case .medium: switch typography.weight {
            case .regular: .regular
            case .medium: .medium
            case .semibold: .semibold
            case .bold: .bold
        }
        case .display: switch typography.displayWeight {
            case .medium: .medium
            case .semibold: .semibold
            case .bold: .bold
            case .heavy: .heavy
        }
        }
        if let family = font == .display ? style.displayFont : style.textFont {
            return .custom(family, fixedSize: size).weight(weight)
        }
        if BrandFont.isAvailable {
            if weight == font.fallbackWeight { return .custom(font.postScriptName, fixedSize: size) }
            return .custom(BrandFont.medium.postScriptName, fixedSize: size).weight(weight)
        }
        return .system(size: size, weight: weight)
    }
}

enum ThemeAppearance: String, CaseIterable {
    case system, day, night

    var scheme: ColorScheme? {
        switch self {
        case .system: nil
        case .day: .light
        case .night: .dark
        }
    }

    var title: String { rawValue.capitalized }
}

/// A temporary look and the locations of its images. Only the preview pane reads it.
struct ThemePresentation: Equatable {
    var look: ResolvedTheme
    var directory: URL?
    var images: [String: URL] = [:]
}

extension EnvironmentValues {
    @Entry var themeContext = ThemeScopeContext.global
    @Entry var themePresentation: ThemePresentation?
}

/// Use inside a panel component so its colors, shapes and fonts share the same scope as its blocks.
@MainActor
@propertyWrapper
struct PanelTheme: DynamicProperty {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.themeContext) private var context
    @Environment(\.themePresentation) private var presentation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var wrappedValue: Theme {
        Theme(scheme, context: context, presentation: presentation, reduceMotion: reduceMotion)
    }
}

extension View {
    /// Apply to a screen or a grid cell with its stable layout identifiers.
    func themeScope(_ context: ThemeScopeContext) -> some View {
        environment(\.themeContext, context)
    }

    /// Keep the enclosing screen while switching to the widget's type and instance.
    func themeWidget(_ type: ThemeWidgetTypeID, instance: ThemeWidgetInstanceID? = nil) -> some View {
        transformEnvironment(\.themeContext) { context in
            context.widgetType = type
            context.widgetInstance = instance
            context.widgetTypeFallback = nil
            context.widgetInstanceFallback = nil
        }
    }

    func themeDigits(_ theme: Theme) -> some View {
        monospacedDigit(theme.style.typography.tabularNumbers)
    }
}

private extension View {
    @ViewBuilder
    func monospacedDigit(_ on: Bool) -> some View {
        if on { monospacedDigit() } else { self }
    }
}
