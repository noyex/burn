import Foundation

/// An sRGB color with alpha, written in themes as `#RGB`, `#RRGGBB` or `#RRGGBBAA`.
struct RGBA: Equatable, Sendable {
    var r: Double
    var g: Double
    var b: Double
    var a: Double

    init(hex: UInt32, alpha: Double = 1) {
        r = Double(hex >> 16 & 0xFF) / 255
        g = Double(hex >> 8 & 0xFF) / 255
        b = Double(hex & 0xFF) / 255
        a = alpha
    }

    init?(_ string: String) {
        var digits = Substring(string.trimmingCharacters(in: .whitespaces))
        guard digits.hasPrefix("#") else { return nil }
        digits.removeFirst()
        if digits.count == 3 { digits = Substring(digits.map { "\($0)\($0)" }.joined()) }
        guard digits.count == 6 || digits.count == 8, digits.allSatisfy(\.isHexDigit),
              let value = UInt64(digits, radix: 16) else { return nil }
        if digits.count == 8 {
            self.init(hex: UInt32(value >> 8), alpha: Double(value & 0xFF) / 255)
        } else {
            self.init(hex: UInt32(value))
        }
    }

    var hex: String {
        let parts = [r, g, b] + (a < 1 ? [a] : [])
        return "#" + parts.map { String(format: "%02X", Int(($0 * 255).rounded())) }.joined()
    }

    /// WCAG relative luminance.
    var luminance: Double {
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    var isLight: Bool { luminance > 0.5 }

    /// Near-black or white, whichever reads better on this fill.
    var readableInk: RGBA {
        let dark = RGBA(hex: 0x141414)
        let onDark = (luminance + 0.05) / (dark.luminance + 0.05)
        let onWhite = 1.05 / (luminance + 0.05)
        return onDark >= onWhite ? dark : RGBA(hex: 0xFFFFFF)
    }
}

/// Every color a theme can set. The raw value is the key in theme files and the CSS variable
/// on Windows, so it is a public contract: add tokens freely, never rename or remove one.
enum ThemeToken: String, CaseIterable, Hashable, Comparable, Sendable {
    case base
    case neutral
    case neutralHover = "neutral-hover"
    case raised
    case text
    case secondary
    case surface
    case switcher
    case switcherInk = "switcher-ink"
    case hairline
    case shadow
    case accent
    case accentInk = "accent-ink"
    case coral
    case coralInk = "coral-ink"
    case mono
    case monoInk = "mono-ink"
    case lavender
    case lavenderInk = "lavender-ink"
    case sky
    case skyInk = "sky-ink"
    case warnOnLight = "warn-on-light"
    case fullOnLight = "full-on-light"
    case warnOnDark = "warn-on-dark"
    case fullOnDark = "full-on-dark"
    case danger
    case menuBarWarn = "menubar-warn"
    case menuBarFull = "menubar-full"
    case selection

    static func < (lhs: ThemeToken, rhs: ThemeToken) -> Bool {
        lhs.rawValue.utf8.lexicographicallyPrecedes(rhs.rawValue.utf8)
    }

    /// Built-in value; nil means "the system color" (menu bar alerts, the selection ring).
    func standard(dark: Bool) -> RGBA? {
        func pick(_ light: UInt32, _ darkHex: UInt32) -> RGBA { RGBA(hex: dark ? darkHex : light) }
        switch self {
        case .base: return pick(0xF7F5F2, 0x161514)
        case .neutral: return pick(0xECE9E4, 0x252321)
        case .neutralHover: return pick(0xE3DFD9, 0x302D2B)
        case .raised: return pick(0xFFFFFF, 0x3D3936)
        case .text: return pick(0x1C1A17, 0xF2EFEA)
        case .secondary: return pick(0x7A746C, 0x9C958C)
        case .surface: return pick(0xFBFAF8, 0x1F1D1B)
        case .switcher: return pick(0x1C1A17, 0x2E2B28)
        case .switcherInk: return RGBA(hex: 0xFFFFFF)
        case .hairline: return dark ? RGBA(hex: 0xFFFFFF, alpha: 0.08) : RGBA(hex: 0x000000, alpha: 0.04)
        case .shadow: return RGBA(hex: 0x000000, alpha: dark ? 0.4 : 0.16)
        case .accent: return RGBA(hex: 0xDFF26B)
        case .accentInk: return RGBA(hex: 0x1A1D06)
        case .coral: return RGBA(hex: 0xD97757)
        case .coralInk: return RGBA(hex: 0xFFFFFF)
        case .mono: return pick(0x141414, 0xF2F1EE)
        case .monoInk: return pick(0xFFFFFF, 0x141414)
        case .lavender: return RGBA(hex: 0xC9C5FF)
        case .lavenderInk: return RGBA(hex: 0x1B1840)
        case .sky: return RGBA(hex: 0xB4DDF7)
        case .skyInk: return RGBA(hex: 0x0C2C42)
        case .warnOnLight: return RGBA(hex: 0xC25E00)
        case .fullOnLight: return RGBA(hex: 0xD92D20)
        case .warnOnDark: return RGBA(hex: 0xFFB340)
        case .fullOnDark: return RGBA(hex: 0xFF6B5E)
        case .danger: return pick(0xFF3B30, 0xFF453A)
        case .menuBarWarn, .menuBarFull, .selection: return nil
        }
    }

    /// Fills whose text color is derived when a theme changes the fill but not the ink.
    static let inkPairs: [(fill: ThemeToken, ink: ThemeToken)] = [
        (.accent, .accentInk), (.switcher, .switcherInk), (.coral, .coralInk),
        (.mono, .monoInk), (.lavender, .lavenderInk), (.sky, .skyInk),
    ]
}

// MARK: - Opaque Scope Identifiers

private func isValidThemeScopeIdentifier(_ raw: String) -> Bool {
    guard !raw.isEmpty else { return false }
    if raw.first?.isWhitespace == true || raw.last?.isWhitespace == true { return false }
    return raw.unicodeScalars.allSatisfy { scalar in
        scalar.value >= 0x20 && scalar.value != 0x7F
    }
}

/// Opaque screen identifier for scoped theme overrides, decoupled from layout definitions.
struct ThemeScreenID: RawRepresentable, Hashable, Comparable, Codable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    let rawValue: String

    init(rawValue: String) { self.rawValue = rawValue }
    init(_ rawValue: String) { self.rawValue = rawValue }
    init(stringLiteral value: String) { self.rawValue = value }
    init(from decoder: Decoder) throws {
        self.rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    var description: String { rawValue }
    var isValid: Bool { isValidThemeScopeIdentifier(rawValue) }

    static func isValid(_ rawValue: String) -> Bool { isValidThemeScopeIdentifier(rawValue) }

    static func < (lhs: ThemeScreenID, rhs: ThemeScreenID) -> Bool {
        lhs.rawValue.utf8.lexicographicallyPrecedes(rhs.rawValue.utf8)
    }
}

/// Opaque widget type identifier for scoped theme overrides, decoupled from widget catalog definitions.
struct ThemeWidgetTypeID: RawRepresentable, Hashable, Comparable, Codable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    let rawValue: String

    init(rawValue: String) { self.rawValue = rawValue }
    init(_ rawValue: String) { self.rawValue = rawValue }
    init(stringLiteral value: String) { self.rawValue = value }
    init(from decoder: Decoder) throws {
        self.rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    var description: String { rawValue }
    var isValid: Bool { isValidThemeScopeIdentifier(rawValue) }

    static func isValid(_ rawValue: String) -> Bool { isValidThemeScopeIdentifier(rawValue) }

    static func < (lhs: ThemeWidgetTypeID, rhs: ThemeWidgetTypeID) -> Bool {
        lhs.rawValue.utf8.lexicographicallyPrecedes(rhs.rawValue.utf8)
    }
}

/// Opaque widget instance identifier for scoped theme overrides, decoupled from layout storage.
struct ThemeWidgetInstanceID: RawRepresentable, Hashable, Comparable, Codable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    let rawValue: String

    init(rawValue: String) { self.rawValue = rawValue }
    init(_ rawValue: String) { self.rawValue = rawValue }
    init(stringLiteral value: String) { self.rawValue = value }
    init(from decoder: Decoder) throws {
        self.rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    var description: String { rawValue }
    var isValid: Bool { isValidThemeScopeIdentifier(rawValue) }

    static func isValid(_ rawValue: String) -> Bool { isValidThemeScopeIdentifier(rawValue) }

    static func < (lhs: ThemeWidgetInstanceID, rhs: ThemeWidgetInstanceID) -> Bool {
        lhs.rawValue.utf8.lexicographicallyPrecedes(rhs.rawValue.utf8)
    }
}

/// A single layer in the theme override hierarchy: global > screen > widget type > widget instance.
enum ThemeScope: Hashable, Sendable {
    case global
    case screen(ThemeScreenID)
    case widgetType(ThemeWidgetTypeID)
    case widgetInstance(ThemeWidgetInstanceID)

    /// Resolution precedence where higher values override lower values.
    var precedence: Int {
        switch self {
        case .global: 0
        case .screen: 1
        case .widgetType: 2
        case .widgetInstance: 3
        }
    }

    var jsonPathPrefix: String {
        switch self {
        case .global: ""
        case let .screen(id): "overrides.screens.\(id.rawValue)"
        case let .widgetType(id): "overrides.widget-types.\(id.rawValue)"
        case let .widgetInstance(id): "overrides.widget-instances.\(id.rawValue)"
        }
    }
}

/// Target context used to resolve effective theme values across scopes.
///
/// A fallback is an older id for the same thing, such as `dashboard` for the layout screen
/// `screen-dashboard`. It applies just below its primary id, so theme files written for either
/// keep working and the primary wins where both set a value (same order as Windows).
struct ThemeScopeContext: Hashable, Sendable {
    var screen: ThemeScreenID?
    var widgetType: ThemeWidgetTypeID?
    var widgetInstance: ThemeWidgetInstanceID?
    var screenFallback: ThemeScreenID?
    var widgetTypeFallback: ThemeWidgetTypeID?
    var widgetInstanceFallback: ThemeWidgetInstanceID?

    static let global = ThemeScopeContext()

    init(screen: ThemeScreenID? = nil,
         widgetType: ThemeWidgetTypeID? = nil,
         widgetInstance: ThemeWidgetInstanceID? = nil,
         screenFallback: ThemeScreenID? = nil,
         widgetTypeFallback: ThemeWidgetTypeID? = nil,
         widgetInstanceFallback: ThemeWidgetInstanceID? = nil) {
        self.screen = screen
        self.widgetType = widgetType
        self.widgetInstance = widgetInstance
        self.screenFallback = screenFallback
        self.widgetTypeFallback = widgetTypeFallback
        self.widgetInstanceFallback = widgetInstanceFallback
    }

    /// Active scopes ordered from lowest to highest precedence (later wins).
    var resolutionChain: [ThemeScope] {
        var chain: [ThemeScope] = [.global]
        if let screenFallback, screenFallback != screen { chain.append(.screen(screenFallback)) }
        if let screen { chain.append(.screen(screen)) }
        if let widgetTypeFallback, widgetTypeFallback != widgetType { chain.append(.widgetType(widgetTypeFallback)) }
        if let widgetType { chain.append(.widgetType(widgetType)) }
        if let widgetInstanceFallback, widgetInstanceFallback != widgetInstance {
            chain.append(.widgetInstance(widgetInstanceFallback))
        }
        if let widgetInstance { chain.append(.widgetInstance(widgetInstance)) }
        return chain
    }
}

/// Provenance of a resolved style value, for visual editors and debugging.
enum ThemeValueOrigin: Hashable, Sendable {
    case builtIn
    case scope(ThemeScope)
}

// MARK: - Block Backgrounds

/// What a theme draws on a block on top of its fill color: a gradient, an image, a pattern.
struct BlockBackground: Equatable, Sendable {
    /// A color written out, or another token's color so it follows light and dark.
    enum Paint: Equatable, Sendable {
        case color(RGBA)
        case token(ThemeToken)

        init?(_ string: String) {
            if let color = RGBA(string) {
                self = .color(color)
            } else if let token = ThemeToken(rawValue: string), token.standard(dark: false) != nil {
                // Tokens that default to a system color have nothing to paint with.
                self = .token(token)
            } else {
                return nil
            }
        }
    }

    struct Gradient: Equatable, Sendable {
        var colors: [Paint]
        /// Degrees, as in CSS: 0 runs bottom to top, 90 left to right, 180 top to bottom.
        var angle = 180.0
    }

    struct Pattern: Equatable, Sendable {
        enum Kind: String, CaseIterable, Sendable {
            case dots, grid, lines
            /// Animated: rows of dots rolling like a wave seen from above.
            case wave
            /// Animated: the block filled up to what's left of its limit, with a moving surface.
            case level
            /// Animated: a dot grid whose dots swell and shrink in drifting patches.
            case halftone
            /// Animated: drops of dots falling down columns, leaving a fading trail.
            case rain

            /// Kinds that move while the panel is open.
            var isAnimated: Bool {
                switch self {
                case .dots, .grid, .lines: false
                case .wave, .level, .halftone, .rain: true
                }
            }
        }
        enum Fade: String, CaseIterable, Sendable { case top, bottom }

        var kind: Kind
        var color: Paint
        /// Wave crests, the level's surface and the heads of rain drops; nil uses `color`.
        var highlight: Paint?
        var opacity = 0.25
        /// Distance between marks, and how thick each one is, in points.
        var spacing = 8.0
        var size = 1.5
        /// Edge the pattern fades out toward.
        var fade: Fade?
    }

    struct Image: Equatable, Sendable {
        /// A file in the themes folder.
        var file: String
        var opacity = 1.0
    }

    var gradient: Gradient?
    var image: Image?
    var pattern: Pattern?

    /// Blocks that can carry a background, with the ink a pattern defaults to.
    static let slots: [ThemeToken: ThemeToken] = [
        .accent: .accentInk, .coral: .coralInk, .mono: .monoInk, .lavender: .lavenderInk,
        .sky: .skyInk, .neutral: .text, .surface: .text,
    ]
}

// MARK: - Extended Theme Styling

/// Corner radii and outer block spacing. Mirrors `ResolvedTheme.radius`, `gap`, and `pill`.
struct ThemeShape: Equatable, Sendable {
    var radius = 14.0
    var gap = 6.0
    var pill = 999.0

    static let standard = ThemeShape()
}

/// Optional typography scale, weight and numeral controls.
struct ThemeTypography: Equatable, Sendable {
    static let scaleRange = 0.75...1.5
    static let displayScaleRange = 0.75...1.6

    enum Weight: String, CaseIterable, Sendable {
        case regular, medium, semibold, bold
    }

    enum DisplayWeight: String, CaseIterable, Sendable {
        case medium, semibold, bold, heavy
    }

    struct Override: Equatable, Sendable {
        var scale: Double?
        var displayScale: Double?
        var weight: Weight?
        var displayWeight: DisplayWeight?
        var tabularNumbers: Bool?

        var isEmpty: Bool {
            scale == nil && displayScale == nil && weight == nil && displayWeight == nil && tabularNumbers == nil
        }
    }

    var scale = 1.0
    var displayScale = 1.0
    var weight: Weight = .medium
    var displayWeight: DisplayWeight = .heavy
    var tabularNumbers = true

    static let standard = ThemeTypography()
}

/// Optional block padding and visual density controls.
struct ThemeSpacing: Equatable, Sendable {
    static let paddingRange = 4.0...28.0
    static let itemGapRange = 2.0...20.0

    enum Density: String, CaseIterable, Sendable {
        case compact, comfortable, spacious
    }

    struct Override: Equatable, Sendable {
        var density: Density?
        var padding: Double?
        var itemGap: Double?

        var isEmpty: Bool { density == nil && padding == nil && itemGap == nil }
    }

    var density: Density = .comfortable
    var padding = 12.0
    var itemGap = 8.0

    static let standard = ThemeSpacing()
}

/// Optional block border styling.
struct ThemeBorders: Equatable, Sendable {
    static let widthRange = 0.0...4.0
    static let opacityRange = 0.0...1.0

    enum Style: String, CaseIterable, Sendable {
        case none, solid, dashed
    }

    struct Override: Equatable, Sendable {
        var width: Double?
        var style: Style?
        var color: BlockBackground.Paint?
        var opacity: Double?

        var isEmpty: Bool { width == nil && style == nil && color == nil && opacity == nil }
    }

    var width = 0.5
    var style: Style = .solid
    var color: BlockBackground.Paint = .token(.hairline)
    var opacity = 1.0

    static let standard = ThemeBorders()
}

/// Optional surface depth, shadow, material and translucency styling.
struct ThemeEffects: Equatable, Sendable {
    static let shadowRadiusRange = 0.0...48.0
    static let shadowYRange = -16.0...24.0
    static let shadowOpacityRange = 0.0...1.0
    static let blurRange = 0.0...40.0
    static let opacityRange = 0.2...1.0

    enum ShadowLevel: String, CaseIterable, Sendable {
        case none, subtle, medium, strong
    }

    enum Material: String, CaseIterable, Sendable {
        case solid, translucent, glass
    }

    struct Override: Equatable, Sendable {
        var shadow: ShadowLevel?
        var shadowRadius: Double?
        var shadowY: Double?
        var shadowOpacity: Double?
        var material: Material?
        var blur: Double?
        var opacity: Double?

        var isEmpty: Bool {
            shadow == nil && shadowRadius == nil && shadowY == nil && shadowOpacity == nil
                && material == nil && blur == nil && opacity == nil
        }
    }

    var shadow: ShadowLevel = .medium
    var shadowRadius = 20.0
    var shadowY = 4.0
    var shadowOpacity = 1.0
    var material: Material = .solid
    var blur = 0.0
    var opacity = 1.0

    static let standard = ThemeEffects()
}

/// Optional transition and animation controls.
struct ThemeMotion: Equatable, Sendable {
    static let durationScaleRange = 0.0...2.0

    enum Preset: String, CaseIterable, Sendable {
        case none, subtle, standard, snappy
    }

    struct Override: Equatable, Sendable {
        var preset: Preset?
        var durationScale: Double?
        var animatedPatterns: Bool?
        var respectReduceMotion: Bool?

        var isEmpty: Bool {
            preset == nil && durationScale == nil && animatedPatterns == nil && respectReduceMotion == nil
        }
    }

    var preset: Preset = .standard
    var durationScale = 1.0
    var animatedPatterns = true
    var respectReduceMotion = true

    static let standard = ThemeMotion()
}

/// Optional progress meter and usage chart styling.
struct ThemeMeters: Equatable, Sendable {
    static let thicknessRange = 2.0...20.0
    static let radiusRange = 0.0...999.0
    static let trackOpacityRange = 0.0...1.0

    enum Style: String, CaseIterable, Sendable {
        case bar, segmented, ring, minimal
    }

    enum ChartStyle: String, CaseIterable, Sendable {
        case bar, line, area, spark
    }

    struct Override: Equatable, Sendable {
        var style: Style?
        var chartStyle: ChartStyle?
        var thickness: Double?
        var radius: Double?
        var trackOpacity: Double?
        var showLabels: Bool?
        var fill: BlockBackground.Paint?
        var track: BlockBackground.Paint?

        var isEmpty: Bool {
            style == nil && chartStyle == nil && thickness == nil && radius == nil
                && trackOpacity == nil && showLabels == nil && fill == nil && track == nil
        }
    }

    var style: Style = .bar
    var chartStyle: ChartStyle = .bar
    var thickness = 6.0
    var radius = 999.0
    var trackOpacity = 0.16
    var showLabels = true
    var fill: BlockBackground.Paint?
    var track: BlockBackground.Paint?

    static let standard = ThemeMeters()
}

// MARK: - Scoped Overrides & Resets

/// Identifies a section, field, token or background layer to restore to Burn's built-in default.
enum ThemeResetTarget: Hashable, Comparable, Sendable {
    case all
    case colors
    case light
    case dark
    case color(ThemeToken)
    case lightColor(ThemeToken)
    case darkColor(ThemeToken)
    case shape
    case shapeRadius
    case shapeGap
    case shapePill
    case fonts
    case fontsText
    case fontsDisplay
    case backgrounds
    case background(ThemeToken)
    case backgroundGradient(ThemeToken)
    case backgroundImage(ThemeToken)
    case backgroundPattern(ThemeToken)
    case typography
    case typographyScale
    case typographyDisplayScale
    case typographyWeight
    case typographyDisplayWeight
    case typographyTabularNumbers
    case spacing
    case spacingDensity
    case spacingPadding
    case spacingItemGap
    case borders
    case bordersWidth
    case bordersStyle
    case bordersColor
    case bordersOpacity
    case effects
    case effectsShadow
    case effectsShadowRadius
    case effectsShadowY
    case effectsShadowOpacity
    case effectsMaterial
    case effectsBlur
    case effectsOpacity
    case motion
    case motionPreset
    case motionDurationScale
    case motionAnimatedPatterns
    case motionRespectReduceMotion
    case meters
    case metersStyle
    case metersChartStyle
    case metersThickness
    case metersRadius
    case metersTrackOpacity
    case metersShowLabels
    case metersFill
    case metersTrack

    init?(rawValue: String) {
        switch rawValue {
        case "all": self = .all
        case "colors": self = .colors
        case "light": self = .light
        case "dark": self = .dark
        case "shape": self = .shape
        case "shape.radius": self = .shapeRadius
        case "shape.gap": self = .shapeGap
        case "shape.pill": self = .shapePill
        case "fonts": self = .fonts
        case "fonts.text": self = .fontsText
        case "fonts.display": self = .fontsDisplay
        case "backgrounds": self = .backgrounds
        case "typography": self = .typography
        case "typography.scale": self = .typographyScale
        case "typography.display-scale": self = .typographyDisplayScale
        case "typography.weight": self = .typographyWeight
        case "typography.display-weight": self = .typographyDisplayWeight
        case "typography.tabular-numbers": self = .typographyTabularNumbers
        case "spacing": self = .spacing
        case "spacing.density": self = .spacingDensity
        case "spacing.padding": self = .spacingPadding
        case "spacing.item-gap": self = .spacingItemGap
        case "borders": self = .borders
        case "borders.width": self = .bordersWidth
        case "borders.style": self = .bordersStyle
        case "borders.color": self = .bordersColor
        case "borders.opacity": self = .bordersOpacity
        case "effects": self = .effects
        case "effects.shadow": self = .effectsShadow
        case "effects.shadow-radius": self = .effectsShadowRadius
        case "effects.shadow-y": self = .effectsShadowY
        case "effects.shadow-opacity": self = .effectsShadowOpacity
        case "effects.material": self = .effectsMaterial
        case "effects.blur": self = .effectsBlur
        case "effects.opacity": self = .effectsOpacity
        case "motion": self = .motion
        case "motion.preset": self = .motionPreset
        case "motion.duration-scale": self = .motionDurationScale
        case "motion.animated-patterns": self = .motionAnimatedPatterns
        case "motion.respect-reduce-motion": self = .motionRespectReduceMotion
        case "meters": self = .meters
        case "meters.style": self = .metersStyle
        case "meters.chart-style": self = .metersChartStyle
        case "meters.thickness": self = .metersThickness
        case "meters.radius": self = .metersRadius
        case "meters.track-opacity": self = .metersTrackOpacity
        case "meters.show-labels": self = .metersShowLabels
        case "meters.fill": self = .metersFill
        case "meters.track": self = .metersTrack
        default:
            let parts = rawValue.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            switch parts.count {
            case 2:
                guard let token = ThemeToken(rawValue: parts[1]) else { return nil }
                switch parts[0] {
                case "colors": self = .color(token)
                case "light": self = .lightColor(token)
                case "dark": self = .darkColor(token)
                case "backgrounds" where BlockBackground.slots[token] != nil: self = .background(token)
                default: return nil
                }
            case 3 where parts[0] == "backgrounds":
                guard let slot = ThemeToken(rawValue: parts[1]), BlockBackground.slots[slot] != nil else { return nil }
                switch parts[2] {
                case "gradient": self = .backgroundGradient(slot)
                case "image": self = .backgroundImage(slot)
                case "pattern": self = .backgroundPattern(slot)
                default: return nil
                }
            default:
                return nil
            }
        }
    }

    var rawValue: String {
        switch self {
        case .all: "all"
        case .colors: "colors"
        case .light: "light"
        case .dark: "dark"
        case let .color(token): "colors.\(token.rawValue)"
        case let .lightColor(token): "light.\(token.rawValue)"
        case let .darkColor(token): "dark.\(token.rawValue)"
        case .shape: "shape"
        case .shapeRadius: "shape.radius"
        case .shapeGap: "shape.gap"
        case .shapePill: "shape.pill"
        case .fonts: "fonts"
        case .fontsText: "fonts.text"
        case .fontsDisplay: "fonts.display"
        case .backgrounds: "backgrounds"
        case let .background(slot): "backgrounds.\(slot.rawValue)"
        case let .backgroundGradient(slot): "backgrounds.\(slot.rawValue).gradient"
        case let .backgroundImage(slot): "backgrounds.\(slot.rawValue).image"
        case let .backgroundPattern(slot): "backgrounds.\(slot.rawValue).pattern"
        case .typography: "typography"
        case .typographyScale: "typography.scale"
        case .typographyDisplayScale: "typography.display-scale"
        case .typographyWeight: "typography.weight"
        case .typographyDisplayWeight: "typography.display-weight"
        case .typographyTabularNumbers: "typography.tabular-numbers"
        case .spacing: "spacing"
        case .spacingDensity: "spacing.density"
        case .spacingPadding: "spacing.padding"
        case .spacingItemGap: "spacing.item-gap"
        case .borders: "borders"
        case .bordersWidth: "borders.width"
        case .bordersStyle: "borders.style"
        case .bordersColor: "borders.color"
        case .bordersOpacity: "borders.opacity"
        case .effects: "effects"
        case .effectsShadow: "effects.shadow"
        case .effectsShadowRadius: "effects.shadow-radius"
        case .effectsShadowY: "effects.shadow-y"
        case .effectsShadowOpacity: "effects.shadow-opacity"
        case .effectsMaterial: "effects.material"
        case .effectsBlur: "effects.blur"
        case .effectsOpacity: "effects.opacity"
        case .motion: "motion"
        case .motionPreset: "motion.preset"
        case .motionDurationScale: "motion.duration-scale"
        case .motionAnimatedPatterns: "motion.animated-patterns"
        case .motionRespectReduceMotion: "motion.respect-reduce-motion"
        case .meters: "meters"
        case .metersStyle: "meters.style"
        case .metersChartStyle: "meters.chart-style"
        case .metersThickness: "meters.thickness"
        case .metersRadius: "meters.radius"
        case .metersTrackOpacity: "meters.track-opacity"
        case .metersShowLabels: "meters.show-labels"
        case .metersFill: "meters.fill"
        case .metersTrack: "meters.track"
        }
    }

    static func < (lhs: ThemeResetTarget, rhs: ThemeResetTarget) -> Bool {
        lhs.rawValue.utf8.lexicographicallyPrecedes(rhs.rawValue.utf8)
    }
}

/// Style overrides applied at a single scope layer. Omitted fields inherit from enclosing scopes;
/// `resets` restore targeted fields or sections to Burn's built-in defaults before local fields apply.
struct ThemeOverride: Equatable, Sendable {
    var resets: Set<ThemeResetTarget> = []
    var light: [ThemeToken: RGBA] = [:]
    var dark: [ThemeToken: RGBA] = [:]
    var radius: Double?
    var gap: Double?
    var pill: Double?
    var textFont: String?
    var displayFont: String?
    var backgrounds: [ThemeToken: BlockBackground] = [:]
    var typography = ThemeTypography.Override()
    var spacing = ThemeSpacing.Override()
    var borders = ThemeBorders.Override()
    var effects = ThemeEffects.Override()
    var motion = ThemeMotion.Override()
    var meters = ThemeMeters.Override()

    var isEmpty: Bool {
        resets.isEmpty && light.isEmpty && dark.isEmpty
            && radius == nil && gap == nil && pill == nil
            && textFont == nil && displayFont == nil
            && backgrounds.isEmpty
            && typography.isEmpty && spacing.isEmpty && borders.isEmpty
            && effects.isEmpty && motion.isEmpty && meters.isEmpty
    }
}

/// Scoped theme override tables keyed by opaque identifiers.
struct ThemeOverrides: Equatable, Sendable {
    var screens: [ThemeScreenID: ThemeOverride] = [:]
    var widgetTypes: [ThemeWidgetTypeID: ThemeOverride] = [:]
    var widgetInstances: [ThemeWidgetInstanceID: ThemeOverride] = [:]

    var isEmpty: Bool { screens.isEmpty && widgetTypes.isEmpty && widgetInstances.isEmpty }

    subscript(_ scope: ThemeScope) -> ThemeOverride? {
        get {
            switch scope {
            case .global: nil
            case let .screen(id): screens[id]
            case let .widgetType(id): widgetTypes[id]
            case let .widgetInstance(id): widgetInstances[id]
            }
        }
        set {
            let value = newValue?.isEmpty == true ? nil : newValue
            switch scope {
            case .global: break
            case let .screen(id): screens[id] = value
            case let .widgetType(id): widgetTypes[id] = value
            case let .widgetInstance(id): widgetInstances[id] = value
            }
        }
    }
}

// MARK: - Diagnostics & Resolution Provenance

/// Structured validation or parsing diagnostic emitted for a theme.
struct ThemeDiagnostic: Equatable, Sendable {
    enum Severity: String, Equatable, Sendable {
        case warning
        case error
    }

    enum Code: String, Equatable, Sendable {
        case invalidJson = "invalid-json"
        case invalidRoot = "invalid-root"
        case unknownKey = "unknown-key"
        case invalidType = "invalid-type"
        case unknownToken = "unknown-token"
        case invalidColor = "invalid-color"
        case invalidPaint = "invalid-paint"
        case outOfRange = "out-of-range"
        case invalidEnum = "invalid-enum"
        case missingFont = "missing-font"
        case invalidFont = "invalid-font"
        case invalidImagePath = "invalid-image-path"
        case missingImage = "missing-image"
        case invalidGradient = "invalid-gradient"
        case invalidBackgroundSlot = "invalid-background-slot"
        case invalidScopeId = "invalid-scope-id"
        case invalidResetTarget = "invalid-reset-target"
    }

    var severity: Severity
    var code: Code
    var path: String
    var scope: ThemeScope
    var message: String
}

/// Outcome of parsing a theme file with both resolved values and structured diagnostics.
struct ThemeParseResult: Equatable, Sendable {
    var theme: ResolvedTheme
    var diagnostics: [ThemeDiagnostic]

    var issues: [String] { diagnostics.map(\.message) }
    var hasErrors: Bool { diagnostics.contains { $0.severity == .error } }
    var isValid: Bool { diagnostics.isEmpty }
}

/// Tracks which scope (or built-in default) produced each resolved style property.
struct ThemeValueOrigins: Equatable, Sendable {
    struct BackgroundOrigins: Equatable, Sendable {
        var gradient: ThemeValueOrigin = .builtIn
        var image: ThemeValueOrigin = .builtIn
        var pattern: ThemeValueOrigin = .builtIn
    }

    struct TypographyOrigins: Equatable, Sendable {
        var scale: ThemeValueOrigin = .builtIn
        var displayScale: ThemeValueOrigin = .builtIn
        var weight: ThemeValueOrigin = .builtIn
        var displayWeight: ThemeValueOrigin = .builtIn
        var tabularNumbers: ThemeValueOrigin = .builtIn
    }

    struct SpacingOrigins: Equatable, Sendable {
        var density: ThemeValueOrigin = .builtIn
        var padding: ThemeValueOrigin = .builtIn
        var itemGap: ThemeValueOrigin = .builtIn
    }

    struct BordersOrigins: Equatable, Sendable {
        var width: ThemeValueOrigin = .builtIn
        var style: ThemeValueOrigin = .builtIn
        var color: ThemeValueOrigin = .builtIn
        var opacity: ThemeValueOrigin = .builtIn
    }

    struct EffectsOrigins: Equatable, Sendable {
        var shadow: ThemeValueOrigin = .builtIn
        var shadowRadius: ThemeValueOrigin = .builtIn
        var shadowY: ThemeValueOrigin = .builtIn
        var shadowOpacity: ThemeValueOrigin = .builtIn
        var material: ThemeValueOrigin = .builtIn
        var blur: ThemeValueOrigin = .builtIn
        var opacity: ThemeValueOrigin = .builtIn
    }

    struct MotionOrigins: Equatable, Sendable {
        var preset: ThemeValueOrigin = .builtIn
        var durationScale: ThemeValueOrigin = .builtIn
        var animatedPatterns: ThemeValueOrigin = .builtIn
        var respectReduceMotion: ThemeValueOrigin = .builtIn
    }

    struct MetersOrigins: Equatable, Sendable {
        var style: ThemeValueOrigin = .builtIn
        var chartStyle: ThemeValueOrigin = .builtIn
        var thickness: ThemeValueOrigin = .builtIn
        var radius: ThemeValueOrigin = .builtIn
        var trackOpacity: ThemeValueOrigin = .builtIn
        var showLabels: ThemeValueOrigin = .builtIn
        var fill: ThemeValueOrigin = .builtIn
        var track: ThemeValueOrigin = .builtIn
    }

    var light: [ThemeToken: ThemeValueOrigin] = [:]
    var dark: [ThemeToken: ThemeValueOrigin] = [:]
    var radius: ThemeValueOrigin = .builtIn
    var gap: ThemeValueOrigin = .builtIn
    var pill: ThemeValueOrigin = .builtIn
    var textFont: ThemeValueOrigin = .builtIn
    var displayFont: ThemeValueOrigin = .builtIn
    var backgrounds: [ThemeToken: BackgroundOrigins] = [:]
    var typography = TypographyOrigins()
    var spacing = SpacingOrigins()
    var borders = BordersOrigins()
    var effects = EffectsOrigins()
    var motion = MotionOrigins()
    var meters = MetersOrigins()

    func color(_ token: ThemeToken, dark isDark: Bool) -> ThemeValueOrigin {
        (isDark ? dark : light)[token] ?? .builtIn
    }
}

/// Flattened effective theme for a scope context paired with value provenance.
struct ThemeResolution: Equatable, Sendable {
    var context: ThemeScopeContext
    var theme: ResolvedTheme
    var origins: ThemeValueOrigins
}

// MARK: - Resolved Theme

/// A theme file laid over the built-in look. Whatever the file leaves out keeps its built-in
/// value, so a theme written for an older Burn keeps working when new tokens appear.
struct ResolvedTheme: Equatable, Sendable {
    static let radiusRange = 0.0...24.0
    static let gapRange = 2.0...12.0
    static let pillRange = 0.0...999.0

    var name = "Default"
    private(set) var light: [ThemeToken: RGBA] = [:]
    private(set) var dark: [ThemeToken: RGBA] = [:]
    var radius = 14.0
    var gap = 6.0
    /// Corner radius of buttons, pills and the tab switcher; the default is fully round.
    var pill = 999.0
    private(set) var backgrounds: [ThemeToken: BlockBackground] = [:]
    /// Font family for text and for the big numbers; nil keeps Bricolage Grotesque.
    var textFont: String?
    var displayFont: String?
    var typography = ThemeTypography.standard
    var spacing = ThemeSpacing.standard
    var borders = ThemeBorders.standard
    var effects = ThemeEffects.standard
    var motion = ThemeMotion.standard
    var meters = ThemeMeters.standard
    var overrides = ThemeOverrides()

    /// Tracks which global fields were set explicitly in the theme file so scoped resolution
    /// preserves accurate provenance and ink/display-font inheritance.
    private var globalExplicit = GlobalExplicit()

    private struct GlobalExplicit: Equatable, Sendable {
        var derivedLight: Set<ThemeToken> = []
        var derivedDark: Set<ThemeToken> = []
        var displayFontInherited = false
        var radius = false
        var gap = false
        var pill = false
        var typography = Set<String>()
        var spacing = Set<String>()
        var borders = Set<String>()
        var effects = Set<String>()
        var motion = Set<String>()
        var meters = Set<String>()
    }

    var shape: ThemeShape {
        get { ThemeShape(radius: radius, gap: gap, pill: pill) }
        set {
            radius = newValue.radius
            gap = newValue.gap
            pill = newValue.pill
        }
    }

    static let standard = ResolvedTheme()

    func color(_ token: ThemeToken, dark isDark: Bool) -> RGBA? {
        (isDark ? dark : light)[token] ?? token.standard(dark: isDark)
    }

    /// Up to three colors that tell this theme from the others, most important first.
    func swatch(dark isDark: Bool) -> [RGBA] {
        func resolve(_ paint: BlockBackground.Paint) -> RGBA? {
            switch paint {
            case let .color(rgba): rgba
            case let .token(token): color(token, dark: isDark)
            }
        }
        var candidates: [RGBA?] = [color(.coral, dark: isDark), color(.accent, dark: isDark)]
        // A theme whose blocks share one fill is told apart by what it draws on them.
        for slot in [ThemeToken.coral, .accent] {
            if let pattern = backgrounds[slot]?.pattern { candidates.append(resolve(pattern.color)) }
            candidates += backgrounds[slot]?.gradient?.colors.map(resolve) ?? []
        }
        candidates += [ThemeToken.lavender, .sky, .mono, .text, .secondary].map { color($0, dark: isDark) }
        var picked: [RGBA] = []
        for case let candidate? in candidates where candidate.a > 0.5 && picked.count < 3 {
            let distinct = picked.allSatisfy { other in
                let d = [candidate.r - other.r, candidate.g - other.g, candidate.b - other.b]
                return (d[0] * d[0] + d[1] * d[1] + d[2] * d[2]).squareRoot() > 0.12
            }
            if distinct { picked.append(candidate) }
        }
        return picked.isEmpty ? [RGBA(hex: 0x808080)] : picked
    }

    // MARK: Scoped Resolution & Editing Helpers

    /// Returns the override layer for a non-global scope, if any.
    func override(for scope: ThemeScope) -> ThemeOverride? {
        overrides[scope]
    }

    /// Returns a copy with `override` stored at `scope` (nil or empty clears the scope to inherit).
    func settingOverride(_ override: ThemeOverride?, for scope: ThemeScope) -> ResolvedTheme {
        var copy = self
        copy.overrides[scope] = override
        return copy
    }

    /// Returns a copy with additional `targets` reset to built-in defaults in `scope`.
    func resetting(_ targets: Set<ThemeResetTarget>, in scope: ThemeScope) -> ResolvedTheme {
        guard scope != .global, !targets.isEmpty else { return self }
        var copy = self
        var layer = copy.overrides[scope] ?? ThemeOverride()
        layer.resets.formUnion(targets)
        copy.overrides[scope] = layer
        return copy
    }

    /// Flattens this theme for a scope context in precedence order:
    /// global > screen > widget type > widget instance (later wins).
    func resolved(for context: ThemeScopeContext) -> ResolvedTheme {
        resolution(for: context).theme
    }

    /// Convenience overload for resolving a theme with optional opaque identifiers.
    func resolved(screen: ThemeScreenID? = nil,
                  widgetType: ThemeWidgetTypeID? = nil,
                  widgetInstance: ThemeWidgetInstanceID? = nil) -> ResolvedTheme {
        resolved(for: ThemeScopeContext(screen: screen, widgetType: widgetType, widgetInstance: widgetInstance))
    }

    /// Resolves effective theme values together with value provenance across active scopes.
    func resolution(for context: ThemeScopeContext) -> ThemeResolution {
        var resolved = self
        resolved.overrides = ThemeOverrides()
        var origins = initialGlobalOrigins()

        var derivedLight = globalExplicit.derivedLight
        var derivedDark = globalExplicit.derivedDark
        var displayFontInherited = globalExplicit.displayFontInherited

        for scope in context.resolutionChain.dropFirst() {
            guard let layer = overrides[scope], !layer.isEmpty else { continue }
            Self.apply(layer: layer,
                       scope: scope,
                       to: &resolved,
                       origins: &origins,
                       derivedLight: &derivedLight,
                       derivedDark: &derivedDark,
                       displayFontInherited: &displayFontInherited)
        }

        resolved.globalExplicit = GlobalExplicit()
        resolved.globalExplicit.derivedLight = derivedLight
        resolved.globalExplicit.derivedDark = derivedDark
        resolved.globalExplicit.displayFontInherited = displayFontInherited
        return ThemeResolution(context: context, theme: resolved, origins: origins)
    }

    private func initialGlobalOrigins() -> ThemeValueOrigins {
        var origins = ThemeValueOrigins()
        let g = ThemeValueOrigin.scope(.global)
        for token in light.keys { origins.light[token] = g }
        for token in dark.keys { origins.dark[token] = g }
        if globalExplicit.radius || radius != ThemeShape.standard.radius { origins.radius = g }
        if globalExplicit.gap || gap != ThemeShape.standard.gap { origins.gap = g }
        if globalExplicit.pill || pill != ThemeShape.standard.pill { origins.pill = g }
        if textFont != nil { origins.textFont = g }
        if displayFont != nil { origins.displayFont = g }
        for (slot, bg) in backgrounds {
            var bgOrigins = ThemeValueOrigins.BackgroundOrigins()
            if bg.gradient != nil { bgOrigins.gradient = g }
            if bg.image != nil { bgOrigins.image = g }
            if bg.pattern != nil { bgOrigins.pattern = g }
            origins.backgrounds[slot] = bgOrigins
        }
        if globalExplicit.typography.contains("scale") || typography.scale != ThemeTypography.standard.scale {
            origins.typography.scale = g
        }
        if globalExplicit.typography.contains("display-scale") || typography.displayScale != ThemeTypography.standard.displayScale {
            origins.typography.displayScale = g
        }
        if globalExplicit.typography.contains("weight") || typography.weight != ThemeTypography.standard.weight {
            origins.typography.weight = g
        }
        if globalExplicit.typography.contains("display-weight") || typography.displayWeight != ThemeTypography.standard.displayWeight {
            origins.typography.displayWeight = g
        }
        if globalExplicit.typography.contains("tabular-numbers") || typography.tabularNumbers != ThemeTypography.standard.tabularNumbers {
            origins.typography.tabularNumbers = g
        }
        if globalExplicit.spacing.contains("density") || spacing.density != ThemeSpacing.standard.density {
            origins.spacing.density = g
        }
        if globalExplicit.spacing.contains("padding") || spacing.padding != ThemeSpacing.standard.padding {
            origins.spacing.padding = g
        }
        if globalExplicit.spacing.contains("item-gap") || spacing.itemGap != ThemeSpacing.standard.itemGap {
            origins.spacing.itemGap = g
        }
        if globalExplicit.borders.contains("width") || borders.width != ThemeBorders.standard.width {
            origins.borders.width = g
        }
        if globalExplicit.borders.contains("style") || borders.style != ThemeBorders.standard.style {
            origins.borders.style = g
        }
        if globalExplicit.borders.contains("color") || borders.color != ThemeBorders.standard.color {
            origins.borders.color = g
        }
        if globalExplicit.borders.contains("opacity") || borders.opacity != ThemeBorders.standard.opacity {
            origins.borders.opacity = g
        }
        if globalExplicit.effects.contains("shadow") || effects.shadow != ThemeEffects.standard.shadow {
            origins.effects.shadow = g
        }
        if globalExplicit.effects.contains("shadow-radius") || effects.shadowRadius != ThemeEffects.standard.shadowRadius {
            origins.effects.shadowRadius = g
        }
        if globalExplicit.effects.contains("shadow-y") || effects.shadowY != ThemeEffects.standard.shadowY {
            origins.effects.shadowY = g
        }
        if globalExplicit.effects.contains("shadow-opacity") || effects.shadowOpacity != ThemeEffects.standard.shadowOpacity {
            origins.effects.shadowOpacity = g
        }
        if globalExplicit.effects.contains("material") || effects.material != ThemeEffects.standard.material {
            origins.effects.material = g
        }
        if globalExplicit.effects.contains("blur") || effects.blur != ThemeEffects.standard.blur {
            origins.effects.blur = g
        }
        if globalExplicit.effects.contains("opacity") || effects.opacity != ThemeEffects.standard.opacity {
            origins.effects.opacity = g
        }
        if globalExplicit.motion.contains("preset") || motion.preset != ThemeMotion.standard.preset {
            origins.motion.preset = g
        }
        if globalExplicit.motion.contains("duration-scale") || motion.durationScale != ThemeMotion.standard.durationScale {
            origins.motion.durationScale = g
        }
        if globalExplicit.motion.contains("animated-patterns") || motion.animatedPatterns != ThemeMotion.standard.animatedPatterns {
            origins.motion.animatedPatterns = g
        }
        if globalExplicit.motion.contains("respect-reduce-motion") || motion.respectReduceMotion != ThemeMotion.standard.respectReduceMotion {
            origins.motion.respectReduceMotion = g
        }
        if globalExplicit.meters.contains("style") || meters.style != ThemeMeters.standard.style {
            origins.meters.style = g
        }
        if globalExplicit.meters.contains("chart-style") || meters.chartStyle != ThemeMeters.standard.chartStyle {
            origins.meters.chartStyle = g
        }
        if globalExplicit.meters.contains("thickness") || meters.thickness != ThemeMeters.standard.thickness {
            origins.meters.thickness = g
        }
        if globalExplicit.meters.contains("radius") || meters.radius != ThemeMeters.standard.radius {
            origins.meters.radius = g
        }
        if globalExplicit.meters.contains("track-opacity") || meters.trackOpacity != ThemeMeters.standard.trackOpacity {
            origins.meters.trackOpacity = g
        }
        if globalExplicit.meters.contains("show-labels") || meters.showLabels != ThemeMeters.standard.showLabels {
            origins.meters.showLabels = g
        }
        if globalExplicit.meters.contains("fill") || meters.fill != nil {
            origins.meters.fill = g
        }
        if globalExplicit.meters.contains("track") || meters.track != nil {
            origins.meters.track = g
        }
        return origins
    }

    private static func apply(layer: ThemeOverride,
                              scope: ThemeScope,
                              to theme: inout ResolvedTheme,
                              origins: inout ThemeValueOrigins,
                              derivedLight: inout Set<ThemeToken>,
                              derivedDark: inout Set<ThemeToken>,
                              displayFontInherited: inout Bool) {
        // 1. Apply explicit resets back to built-in defaults before this scope's values.
        for target in layer.resets.sorted() {
            applyReset(target,
                       to: &theme,
                       origins: &origins,
                       derivedLight: &derivedLight,
                       derivedDark: &derivedDark,
                       displayFontInherited: &displayFontInherited)
        }

        let origin = ThemeValueOrigin.scope(scope)

        // 2. Apply colors (explicit tokens + readable ink derivation when a fill changes without its ink).
        for (token, color) in layer.light {
            theme.light[token] = color
            derivedLight.remove(token)
            origins.light[token] = origin
        }
        for (token, color) in layer.dark {
            theme.dark[token] = color
            derivedDark.remove(token)
            origins.dark[token] = origin
        }
        for pair in ThemeToken.inkPairs {
            if let fill = layer.light[pair.fill], layer.light[pair.ink] == nil {
                theme.light[pair.ink] = fill.readableInk
                derivedLight.insert(pair.ink)
                origins.light[pair.ink] = origin
            }
            if let fill = layer.dark[pair.fill], layer.dark[pair.ink] == nil {
                theme.dark[pair.ink] = fill.readableInk
                derivedDark.insert(pair.ink)
                origins.dark[pair.ink] = origin
            }
        }

        // 3. Shape.
        if let radius = layer.radius { theme.radius = radius; origins.radius = origin }
        if let gap = layer.gap { theme.gap = gap; origins.gap = origin }
        if let pill = layer.pill { theme.pill = pill; origins.pill = origin }

        // 4. Fonts (display follows text unless display was explicitly set independently).
        if let textFont = layer.textFont {
            theme.textFont = textFont
            origins.textFont = origin
            if layer.displayFont == nil, theme.displayFont == nil || displayFontInherited {
                theme.displayFont = textFont
                origins.displayFont = origin
                displayFontInherited = true
            }
        }
        if let displayFont = layer.displayFont {
            theme.displayFont = displayFont
            origins.displayFont = origin
            displayFontInherited = false
        }

        // 5. Backgrounds (merge layer by layer per slot).
        for (slot, patch) in layer.backgrounds {
            var current = theme.backgrounds[slot] ?? BlockBackground()
            var bgOrigins = origins.backgrounds[slot] ?? ThemeValueOrigins.BackgroundOrigins()
            if let gradient = patch.gradient { current.gradient = gradient; bgOrigins.gradient = origin }
            if let image = patch.image { current.image = image; bgOrigins.image = origin }
            if let pattern = patch.pattern { current.pattern = pattern; bgOrigins.pattern = origin }
            if current != BlockBackground() {
                theme.backgrounds[slot] = current
                origins.backgrounds[slot] = bgOrigins
            }
        }

        // 6. Typography.
        if let v = layer.typography.scale { theme.typography.scale = v; origins.typography.scale = origin }
        if let v = layer.typography.displayScale { theme.typography.displayScale = v; origins.typography.displayScale = origin }
        if let v = layer.typography.weight { theme.typography.weight = v; origins.typography.weight = origin }
        if let v = layer.typography.displayWeight { theme.typography.displayWeight = v; origins.typography.displayWeight = origin }
        if let v = layer.typography.tabularNumbers { theme.typography.tabularNumbers = v; origins.typography.tabularNumbers = origin }

        // 7. Spacing.
        if let v = layer.spacing.density { theme.spacing.density = v; origins.spacing.density = origin }
        if let v = layer.spacing.padding { theme.spacing.padding = v; origins.spacing.padding = origin }
        if let v = layer.spacing.itemGap { theme.spacing.itemGap = v; origins.spacing.itemGap = origin }

        // 8. Borders.
        if let v = layer.borders.width { theme.borders.width = v; origins.borders.width = origin }
        if let v = layer.borders.style { theme.borders.style = v; origins.borders.style = origin }
        if let v = layer.borders.color { theme.borders.color = v; origins.borders.color = origin }
        if let v = layer.borders.opacity { theme.borders.opacity = v; origins.borders.opacity = origin }

        // 9. Effects.
        if let v = layer.effects.shadow { theme.effects.shadow = v; origins.effects.shadow = origin }
        if let v = layer.effects.shadowRadius { theme.effects.shadowRadius = v; origins.effects.shadowRadius = origin }
        if let v = layer.effects.shadowY { theme.effects.shadowY = v; origins.effects.shadowY = origin }
        if let v = layer.effects.shadowOpacity { theme.effects.shadowOpacity = v; origins.effects.shadowOpacity = origin }
        if let v = layer.effects.material { theme.effects.material = v; origins.effects.material = origin }
        if let v = layer.effects.blur { theme.effects.blur = v; origins.effects.blur = origin }
        if let v = layer.effects.opacity { theme.effects.opacity = v; origins.effects.opacity = origin }

        // 10. Motion.
        if let v = layer.motion.preset { theme.motion.preset = v; origins.motion.preset = origin }
        if let v = layer.motion.durationScale { theme.motion.durationScale = v; origins.motion.durationScale = origin }
        if let v = layer.motion.animatedPatterns { theme.motion.animatedPatterns = v; origins.motion.animatedPatterns = origin }
        if let v = layer.motion.respectReduceMotion { theme.motion.respectReduceMotion = v; origins.motion.respectReduceMotion = origin }

        // 11. Meters.
        if let v = layer.meters.style { theme.meters.style = v; origins.meters.style = origin }
        if let v = layer.meters.chartStyle { theme.meters.chartStyle = v; origins.meters.chartStyle = origin }
        if let v = layer.meters.thickness { theme.meters.thickness = v; origins.meters.thickness = origin }
        if let v = layer.meters.radius { theme.meters.radius = v; origins.meters.radius = origin }
        if let v = layer.meters.trackOpacity { theme.meters.trackOpacity = v; origins.meters.trackOpacity = origin }
        if let v = layer.meters.showLabels { theme.meters.showLabels = v; origins.meters.showLabels = origin }
        if let v = layer.meters.fill { theme.meters.fill = v; origins.meters.fill = origin }
        if let v = layer.meters.track { theme.meters.track = v; origins.meters.track = origin }
    }

    private static func resetColorToken(_ token: ThemeToken,
                                        colors: inout [ThemeToken: RGBA],
                                        derived: inout Set<ThemeToken>,
                                        origins: inout [ThemeToken: ThemeValueOrigin]) {
        colors.removeValue(forKey: token)
        derived.remove(token)
        origins.removeValue(forKey: token)
        if let pair = ThemeToken.inkPairs.first(where: { $0.fill == token }), derived.contains(pair.ink) {
            colors.removeValue(forKey: pair.ink)
            derived.remove(pair.ink)
            origins.removeValue(forKey: pair.ink)
        }
    }

    private static func applyReset(_ target: ThemeResetTarget,
                                   to theme: inout ResolvedTheme,
                                   origins: inout ThemeValueOrigins,
                                   derivedLight: inout Set<ThemeToken>,
                                   derivedDark: inout Set<ThemeToken>,
                                   displayFontInherited: inout Bool) {
        switch target {
        case .all:
            let name = theme.name
            theme = ResolvedTheme.standard
            theme.name = name
            origins = ThemeValueOrigins()
            derivedLight.removeAll()
            derivedDark.removeAll()
            displayFontInherited = false
        case .colors:
            theme.light.removeAll()
            theme.dark.removeAll()
            origins.light.removeAll()
            origins.dark.removeAll()
            derivedLight.removeAll()
            derivedDark.removeAll()
        case .light:
            theme.light.removeAll()
            origins.light.removeAll()
            derivedLight.removeAll()
        case .dark:
            theme.dark.removeAll()
            origins.dark.removeAll()
            derivedDark.removeAll()
        case let .color(token):
            resetColorToken(token, colors: &theme.light, derived: &derivedLight, origins: &origins.light)
            resetColorToken(token, colors: &theme.dark, derived: &derivedDark, origins: &origins.dark)
        case let .lightColor(token):
            resetColorToken(token, colors: &theme.light, derived: &derivedLight, origins: &origins.light)
        case let .darkColor(token):
            resetColorToken(token, colors: &theme.dark, derived: &derivedDark, origins: &origins.dark)
        case .shape:
            theme.shape = .standard
            origins.radius = .builtIn
            origins.gap = .builtIn
            origins.pill = .builtIn
        case .shapeRadius:
            theme.radius = ThemeShape.standard.radius
            origins.radius = .builtIn
        case .shapeGap:
            theme.gap = ThemeShape.standard.gap
            origins.gap = .builtIn
        case .shapePill:
            theme.pill = ThemeShape.standard.pill
            origins.pill = .builtIn
        case .fonts:
            theme.textFont = nil
            theme.displayFont = nil
            origins.textFont = .builtIn
            origins.displayFont = .builtIn
            displayFontInherited = false
        case .fontsText:
            theme.textFont = nil
            origins.textFont = .builtIn
            if displayFontInherited {
                theme.displayFont = nil
                origins.displayFont = .builtIn
                displayFontInherited = false
            }
        case .fontsDisplay:
            theme.displayFont = nil
            origins.displayFont = .builtIn
            displayFontInherited = false
        case .backgrounds:
            theme.backgrounds.removeAll()
            origins.backgrounds.removeAll()
        case let .background(slot):
            theme.backgrounds.removeValue(forKey: slot)
            origins.backgrounds.removeValue(forKey: slot)
        case let .backgroundGradient(slot):
            if var bg = theme.backgrounds[slot] {
                bg.gradient = nil
                if bg == BlockBackground() {
                    theme.backgrounds.removeValue(forKey: slot)
                    origins.backgrounds.removeValue(forKey: slot)
                } else {
                    theme.backgrounds[slot] = bg
                    origins.backgrounds[slot]?.gradient = .builtIn
                }
            }
        case let .backgroundImage(slot):
            if var bg = theme.backgrounds[slot] {
                bg.image = nil
                if bg == BlockBackground() {
                    theme.backgrounds.removeValue(forKey: slot)
                    origins.backgrounds.removeValue(forKey: slot)
                } else {
                    theme.backgrounds[slot] = bg
                    origins.backgrounds[slot]?.image = .builtIn
                }
            }
        case let .backgroundPattern(slot):
            if var bg = theme.backgrounds[slot] {
                bg.pattern = nil
                if bg == BlockBackground() {
                    theme.backgrounds.removeValue(forKey: slot)
                    origins.backgrounds.removeValue(forKey: slot)
                } else {
                    theme.backgrounds[slot] = bg
                    origins.backgrounds[slot]?.pattern = .builtIn
                }
            }
        case .typography:
            theme.typography = .standard
            origins.typography = .init()
        case .typographyScale:
            theme.typography.scale = ThemeTypography.standard.scale
            origins.typography.scale = .builtIn
        case .typographyDisplayScale:
            theme.typography.displayScale = ThemeTypography.standard.displayScale
            origins.typography.displayScale = .builtIn
        case .typographyWeight:
            theme.typography.weight = ThemeTypography.standard.weight
            origins.typography.weight = .builtIn
        case .typographyDisplayWeight:
            theme.typography.displayWeight = ThemeTypography.standard.displayWeight
            origins.typography.displayWeight = .builtIn
        case .typographyTabularNumbers:
            theme.typography.tabularNumbers = ThemeTypography.standard.tabularNumbers
            origins.typography.tabularNumbers = .builtIn
        case .spacing:
            theme.spacing = .standard
            origins.spacing = .init()
        case .spacingDensity:
            theme.spacing.density = ThemeSpacing.standard.density
            origins.spacing.density = .builtIn
        case .spacingPadding:
            theme.spacing.padding = ThemeSpacing.standard.padding
            origins.spacing.padding = .builtIn
        case .spacingItemGap:
            theme.spacing.itemGap = ThemeSpacing.standard.itemGap
            origins.spacing.itemGap = .builtIn
        case .borders:
            theme.borders = .standard
            origins.borders = .init()
        case .bordersWidth:
            theme.borders.width = ThemeBorders.standard.width
            origins.borders.width = .builtIn
        case .bordersStyle:
            theme.borders.style = ThemeBorders.standard.style
            origins.borders.style = .builtIn
        case .bordersColor:
            theme.borders.color = ThemeBorders.standard.color
            origins.borders.color = .builtIn
        case .bordersOpacity:
            theme.borders.opacity = ThemeBorders.standard.opacity
            origins.borders.opacity = .builtIn
        case .effects:
            theme.effects = .standard
            origins.effects = .init()
        case .effectsShadow:
            theme.effects.shadow = ThemeEffects.standard.shadow
            origins.effects.shadow = .builtIn
        case .effectsShadowRadius:
            theme.effects.shadowRadius = ThemeEffects.standard.shadowRadius
            origins.effects.shadowRadius = .builtIn
        case .effectsShadowY:
            theme.effects.shadowY = ThemeEffects.standard.shadowY
            origins.effects.shadowY = .builtIn
        case .effectsShadowOpacity:
            theme.effects.shadowOpacity = ThemeEffects.standard.shadowOpacity
            origins.effects.shadowOpacity = .builtIn
        case .effectsMaterial:
            theme.effects.material = ThemeEffects.standard.material
            origins.effects.material = .builtIn
        case .effectsBlur:
            theme.effects.blur = ThemeEffects.standard.blur
            origins.effects.blur = .builtIn
        case .effectsOpacity:
            theme.effects.opacity = ThemeEffects.standard.opacity
            origins.effects.opacity = .builtIn
        case .motion:
            theme.motion = .standard
            origins.motion = .init()
        case .motionPreset:
            theme.motion.preset = ThemeMotion.standard.preset
            origins.motion.preset = .builtIn
        case .motionDurationScale:
            theme.motion.durationScale = ThemeMotion.standard.durationScale
            origins.motion.durationScale = .builtIn
        case .motionAnimatedPatterns:
            theme.motion.animatedPatterns = ThemeMotion.standard.animatedPatterns
            origins.motion.animatedPatterns = .builtIn
        case .motionRespectReduceMotion:
            theme.motion.respectReduceMotion = ThemeMotion.standard.respectReduceMotion
            origins.motion.respectReduceMotion = .builtIn
        case .meters:
            theme.meters = .standard
            origins.meters = .init()
        case .metersStyle:
            theme.meters.style = ThemeMeters.standard.style
            origins.meters.style = .builtIn
        case .metersChartStyle:
            theme.meters.chartStyle = ThemeMeters.standard.chartStyle
            origins.meters.chartStyle = .builtIn
        case .metersThickness:
            theme.meters.thickness = ThemeMeters.standard.thickness
            origins.meters.thickness = .builtIn
        case .metersRadius:
            theme.meters.radius = ThemeMeters.standard.radius
            origins.meters.radius = .builtIn
        case .metersTrackOpacity:
            theme.meters.trackOpacity = ThemeMeters.standard.trackOpacity
            origins.meters.trackOpacity = .builtIn
        case .metersShowLabels:
            theme.meters.showLabels = ThemeMeters.standard.showLabels
            origins.meters.showLabels = .builtIn
        case .metersFill:
            theme.meters.fill = nil
            origins.meters.fill = .builtIn
        case .metersTrack:
            theme.meters.track = nil
            origins.meters.track = .builtIn
        }
    }

    // MARK: Programmatic Validation

    /// Validates an in-memory theme (including programmatic edits from a visual editor).
    func validate() -> [ThemeDiagnostic] {
        var diagnostics: [ThemeDiagnostic] = []

        func checkRange(_ value: Double, path: String, scope: ThemeScope, in range: ClosedRange<Double>) {
            if !value.isFinite || !range.contains(value) {
                diagnostics.append(ThemeDiagnostic(
                    severity: .warning,
                    code: .outOfRange,
                    path: path,
                    scope: scope,
                    message: "\(path): \(Self.short(value)) is outside \(Self.short(range.lowerBound))–\(Self.short(range.upperBound))."
                ))
            }
        }

        func checkBackgrounds(_ map: [ThemeToken: BlockBackground], prefix: String, scope: ThemeScope) {
            let base = prefix.isEmpty ? "backgrounds" : "\(prefix).backgrounds"
            for slot in map.keys.sorted() {
                let path = "\(base).\(slot.rawValue)"
                guard BlockBackground.slots[slot] != nil else {
                    let names = BlockBackground.slots.keys.map(\.rawValue).sorted().joined(separator: ", ")
                    diagnostics.append(ThemeDiagnostic(
                        severity: .warning,
                        code: .invalidBackgroundSlot,
                        path: path,
                        scope: scope,
                        message: "\(path): not a block. Use one of \(names)."
                    ))
                    continue
                }
                guard let bg = map[slot] else { continue }
                if let gradient = bg.gradient {
                    if gradient.colors.count < 2 {
                        diagnostics.append(ThemeDiagnostic(
                            severity: .warning,
                            code: .invalidGradient,
                            path: "\(path).gradient.colors",
                            scope: scope,
                            message: "\(path).gradient.colors: needs two or more colors (#RRGGBB or token names)."
                        ))
                    }
                    checkRange(gradient.angle, path: "\(path).gradient.angle", scope: scope, in: -360...360)
                }
                if let image = bg.image {
                    if !Self.isSafeImageFileName(image.file) {
                        diagnostics.append(ThemeDiagnostic(
                            severity: .warning,
                            code: .invalidImagePath,
                            path: "\(path).image.file",
                            scope: scope,
                            message: "\(path).image.file: must be the name of a file in the themes folder."
                        ))
                    }
                    checkRange(image.opacity, path: "\(path).image.opacity", scope: scope, in: 0...1)
                }
                if let pattern = bg.pattern {
                    checkRange(pattern.opacity, path: "\(path).pattern.opacity", scope: scope, in: 0...1)
                    checkRange(pattern.spacing, path: "\(path).pattern.spacing", scope: scope, in: 3...64)
                    checkRange(pattern.size, path: "\(path).pattern.size", scope: scope, in: 0.5...16)
                }
            }
        }

        checkRange(radius, path: "shape.radius", scope: .global, in: Self.radiusRange)
        checkRange(gap, path: "shape.gap", scope: .global, in: Self.gapRange)
        checkRange(pill, path: "shape.pill", scope: .global, in: Self.pillRange)
        checkBackgrounds(backgrounds, prefix: "", scope: .global)
        checkRange(typography.scale, path: "typography.scale", scope: .global, in: ThemeTypography.scaleRange)
        checkRange(typography.displayScale, path: "typography.display-scale", scope: .global, in: ThemeTypography.displayScaleRange)
        checkRange(spacing.padding, path: "spacing.padding", scope: .global, in: ThemeSpacing.paddingRange)
        checkRange(spacing.itemGap, path: "spacing.item-gap", scope: .global, in: ThemeSpacing.itemGapRange)
        checkRange(borders.width, path: "borders.width", scope: .global, in: ThemeBorders.widthRange)
        checkRange(borders.opacity, path: "borders.opacity", scope: .global, in: ThemeBorders.opacityRange)
        checkRange(effects.shadowRadius, path: "effects.shadow-radius", scope: .global, in: ThemeEffects.shadowRadiusRange)
        checkRange(effects.shadowY, path: "effects.shadow-y", scope: .global, in: ThemeEffects.shadowYRange)
        checkRange(effects.shadowOpacity, path: "effects.shadow-opacity", scope: .global, in: ThemeEffects.shadowOpacityRange)
        checkRange(effects.blur, path: "effects.blur", scope: .global, in: ThemeEffects.blurRange)
        checkRange(effects.opacity, path: "effects.opacity", scope: .global, in: ThemeEffects.opacityRange)
        checkRange(motion.durationScale, path: "motion.duration-scale", scope: .global, in: ThemeMotion.durationScaleRange)
        checkRange(meters.thickness, path: "meters.thickness", scope: .global, in: ThemeMeters.thicknessRange)
        checkRange(meters.radius, path: "meters.radius", scope: .global, in: ThemeMeters.radiusRange)
        checkRange(meters.trackOpacity, path: "meters.track-opacity", scope: .global, in: ThemeMeters.trackOpacityRange)

        func checkOverride(_ layer: ThemeOverride, scope: ThemeScope, idValid: Bool, bucketPath: String) {
            let prefix = scope.jsonPathPrefix
            if !idValid {
                diagnostics.append(ThemeDiagnostic(
                    severity: .warning,
                    code: .invalidScopeId,
                    path: bucketPath,
                    scope: scope,
                    message: "\(bucketPath): invalid identifier, must be non-empty without leading/trailing whitespace or control characters."
                ))
            }
            if let v = layer.radius { checkRange(v, path: "\(prefix).shape.radius", scope: scope, in: Self.radiusRange) }
            if let v = layer.gap { checkRange(v, path: "\(prefix).shape.gap", scope: scope, in: Self.gapRange) }
            if let v = layer.pill { checkRange(v, path: "\(prefix).shape.pill", scope: scope, in: Self.pillRange) }
            checkBackgrounds(layer.backgrounds, prefix: prefix, scope: scope)
            if let v = layer.typography.scale { checkRange(v, path: "\(prefix).typography.scale", scope: scope, in: ThemeTypography.scaleRange) }
            if let v = layer.typography.displayScale { checkRange(v, path: "\(prefix).typography.display-scale", scope: scope, in: ThemeTypography.displayScaleRange) }
            if let v = layer.spacing.padding { checkRange(v, path: "\(prefix).spacing.padding", scope: scope, in: ThemeSpacing.paddingRange) }
            if let v = layer.spacing.itemGap { checkRange(v, path: "\(prefix).spacing.item-gap", scope: scope, in: ThemeSpacing.itemGapRange) }
            if let v = layer.borders.width { checkRange(v, path: "\(prefix).borders.width", scope: scope, in: ThemeBorders.widthRange) }
            if let v = layer.borders.opacity { checkRange(v, path: "\(prefix).borders.opacity", scope: scope, in: ThemeBorders.opacityRange) }
            if let v = layer.effects.shadowRadius { checkRange(v, path: "\(prefix).effects.shadow-radius", scope: scope, in: ThemeEffects.shadowRadiusRange) }
            if let v = layer.effects.shadowY { checkRange(v, path: "\(prefix).effects.shadow-y", scope: scope, in: ThemeEffects.shadowYRange) }
            if let v = layer.effects.shadowOpacity { checkRange(v, path: "\(prefix).effects.shadow-opacity", scope: scope, in: ThemeEffects.shadowOpacityRange) }
            if let v = layer.effects.blur { checkRange(v, path: "\(prefix).effects.blur", scope: scope, in: ThemeEffects.blurRange) }
            if let v = layer.effects.opacity { checkRange(v, path: "\(prefix).effects.opacity", scope: scope, in: ThemeEffects.opacityRange) }
            if let v = layer.motion.durationScale { checkRange(v, path: "\(prefix).motion.duration-scale", scope: scope, in: ThemeMotion.durationScaleRange) }
            if let v = layer.meters.thickness { checkRange(v, path: "\(prefix).meters.thickness", scope: scope, in: ThemeMeters.thicknessRange) }
            if let v = layer.meters.radius { checkRange(v, path: "\(prefix).meters.radius", scope: scope, in: ThemeMeters.radiusRange) }
            if let v = layer.meters.trackOpacity { checkRange(v, path: "\(prefix).meters.track-opacity", scope: scope, in: ThemeMeters.trackOpacityRange) }
        }

        for id in overrides.screens.keys.sorted() {
            if let layer = overrides.screens[id] {
                checkOverride(layer, scope: .screen(id), idValid: id.isValid, bucketPath: "overrides.screens.\(id.rawValue)")
            }
        }
        for id in overrides.widgetTypes.keys.sorted() {
            if let layer = overrides.widgetTypes[id] {
                checkOverride(layer, scope: .widgetType(id), idValid: id.isValid, bucketPath: "overrides.widget-types.\(id.rawValue)")
            }
        }
        for id in overrides.widgetInstances.keys.sorted() {
            if let layer = overrides.widgetInstances[id] {
                checkOverride(layer, scope: .widgetInstance(id), idValid: id.isValid, bucketPath: "overrides.widget-instances.\(id.rawValue)")
            }
        }

        return diagnostics
    }

    // MARK: Parsing

    /// Reads a theme file. Never fails: anything it can't use is skipped and reported in `issues`.
    static func parse(_ data: Data, name fallbackName: String,
                      fontExists: (String) -> Bool = { _ in true },
                      imageExists: (String) -> Bool = { _ in true }) -> (theme: ResolvedTheme, issues: [String]) {
        let result = parseWithDiagnostics(data, name: fallbackName, fontExists: fontExists, imageExists: imageExists)
        return (result.theme, result.issues)
    }

    /// Reads a theme file and returns both the resolved theme and structured diagnostics.
    static func parseWithDiagnostics(_ data: Data, name fallbackName: String,
                                     fontExists: (String) -> Bool = { _ in true },
                                     imageExists: (String) -> Bool = { _ in true }) -> ThemeParseResult {
        var theme = ResolvedTheme()
        theme.name = fallbackName
        let root: [String: Any]
        do {
            let parsed = try JSONSerialization.jsonObject(with: data)
            guard let object = parsed as? [String: Any] else {
                let diag = ThemeDiagnostic(
                    severity: .error,
                    code: .invalidRoot,
                    path: "",
                    scope: .global,
                    message: "The file must be a JSON object."
                )
                return ThemeParseResult(theme: theme, diagnostics: [diag])
            }
            root = object
        } catch {
            let diag = ThemeDiagnostic(
                severity: .error,
                code: .invalidJson,
                path: "",
                scope: .global,
                message: "Not valid JSON: \(error.localizedDescription)"
            )
            return ThemeParseResult(theme: theme, diagnostics: [diag])
        }

        var parser = ThemeParser()

        let knownRoot: Set<String> = [
            "name", "colors", "light", "dark", "shape", "fonts", "backgrounds",
            "typography", "spacing", "borders", "effects", "motion", "meters", "overrides",
        ]
        for key in Self.sortedKeys(root) where !knownRoot.contains(key) {
            parser.warn(.unknownKey, path: key, scope: .global, message: "Unknown key \"\(key)\".")
        }
        if let name = root["name"] as? String, !name.isEmpty { theme.name = name }

        let globalPatch = parser.parseStyleLayer(root, prefix: "", scope: .global, allowReset: false,
                                                 fontExists: fontExists, imageExists: imageExists)
        theme.light = globalPatch.light
        theme.dark = globalPatch.dark
        for pair in ThemeToken.inkPairs {
            if let fill = theme.light[pair.fill], theme.light[pair.ink] == nil {
                theme.light[pair.ink] = fill.readableInk
                theme.globalExplicit.derivedLight.insert(pair.ink)
            }
            if let fill = theme.dark[pair.fill], theme.dark[pair.ink] == nil {
                theme.dark[pair.ink] = fill.readableInk
                theme.globalExplicit.derivedDark.insert(pair.ink)
            }
        }
        if let v = globalPatch.radius { theme.radius = v; theme.globalExplicit.radius = true }
        if let v = globalPatch.gap { theme.gap = v; theme.globalExplicit.gap = true }
        if let v = globalPatch.pill { theme.pill = v; theme.globalExplicit.pill = true }
        theme.textFont = globalPatch.textFont
        if let displayFont = globalPatch.displayFont {
            theme.displayFont = displayFont
            theme.globalExplicit.displayFontInherited = false
        } else if let textFont = globalPatch.textFont {
            theme.displayFont = textFont
            theme.globalExplicit.displayFontInherited = true
        }
        theme.backgrounds = globalPatch.backgrounds
        if let v = globalPatch.typography.scale { theme.typography.scale = v; theme.globalExplicit.typography.insert("scale") }
        if let v = globalPatch.typography.displayScale { theme.typography.displayScale = v; theme.globalExplicit.typography.insert("display-scale") }
        if let v = globalPatch.typography.weight { theme.typography.weight = v; theme.globalExplicit.typography.insert("weight") }
        if let v = globalPatch.typography.displayWeight { theme.typography.displayWeight = v; theme.globalExplicit.typography.insert("display-weight") }
        if let v = globalPatch.typography.tabularNumbers { theme.typography.tabularNumbers = v; theme.globalExplicit.typography.insert("tabular-numbers") }

        if let v = globalPatch.spacing.density { theme.spacing.density = v; theme.globalExplicit.spacing.insert("density") }
        if let v = globalPatch.spacing.padding { theme.spacing.padding = v; theme.globalExplicit.spacing.insert("padding") }
        if let v = globalPatch.spacing.itemGap { theme.spacing.itemGap = v; theme.globalExplicit.spacing.insert("item-gap") }

        if let v = globalPatch.borders.width { theme.borders.width = v; theme.globalExplicit.borders.insert("width") }
        if let v = globalPatch.borders.style { theme.borders.style = v; theme.globalExplicit.borders.insert("style") }
        if let v = globalPatch.borders.color { theme.borders.color = v; theme.globalExplicit.borders.insert("color") }
        if let v = globalPatch.borders.opacity { theme.borders.opacity = v; theme.globalExplicit.borders.insert("opacity") }

        if let v = globalPatch.effects.shadow { theme.effects.shadow = v; theme.globalExplicit.effects.insert("shadow") }
        if let v = globalPatch.effects.shadowRadius { theme.effects.shadowRadius = v; theme.globalExplicit.effects.insert("shadow-radius") }
        if let v = globalPatch.effects.shadowY { theme.effects.shadowY = v; theme.globalExplicit.effects.insert("shadow-y") }
        if let v = globalPatch.effects.shadowOpacity { theme.effects.shadowOpacity = v; theme.globalExplicit.effects.insert("shadow-opacity") }
        if let v = globalPatch.effects.material { theme.effects.material = v; theme.globalExplicit.effects.insert("material") }
        if let v = globalPatch.effects.blur { theme.effects.blur = v; theme.globalExplicit.effects.insert("blur") }
        if let v = globalPatch.effects.opacity { theme.effects.opacity = v; theme.globalExplicit.effects.insert("opacity") }

        if let v = globalPatch.motion.preset { theme.motion.preset = v; theme.globalExplicit.motion.insert("preset") }
        if let v = globalPatch.motion.durationScale { theme.motion.durationScale = v; theme.globalExplicit.motion.insert("duration-scale") }
        if let v = globalPatch.motion.animatedPatterns { theme.motion.animatedPatterns = v; theme.globalExplicit.motion.insert("animated-patterns") }
        if let v = globalPatch.motion.respectReduceMotion { theme.motion.respectReduceMotion = v; theme.globalExplicit.motion.insert("respect-reduce-motion") }

        if let v = globalPatch.meters.style { theme.meters.style = v; theme.globalExplicit.meters.insert("style") }
        if let v = globalPatch.meters.chartStyle { theme.meters.chartStyle = v; theme.globalExplicit.meters.insert("chart-style") }
        if let v = globalPatch.meters.thickness { theme.meters.thickness = v; theme.globalExplicit.meters.insert("thickness") }
        if let v = globalPatch.meters.radius { theme.meters.radius = v; theme.globalExplicit.meters.insert("radius") }
        if let v = globalPatch.meters.trackOpacity { theme.meters.trackOpacity = v; theme.globalExplicit.meters.insert("track-opacity") }
        if let v = globalPatch.meters.showLabels { theme.meters.showLabels = v; theme.globalExplicit.meters.insert("show-labels") }
        if let v = globalPatch.meters.fill { theme.meters.fill = v; theme.globalExplicit.meters.insert("fill") }
        if let v = globalPatch.meters.track { theme.meters.track = v; theme.globalExplicit.meters.insert("track") }

        theme.overrides = parser.parseOverrides(root, fontExists: fontExists, imageExists: imageExists)

        return ThemeParseResult(theme: theme, diagnostics: parser.diagnostics)
    }

    fileprivate static func sortedKeys(_ object: [String: Any]) -> [String] {
        object.keys.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    }

    fileprivate static func isSafeImageFileName(_ file: String) -> Bool {
        !file.isEmpty && !file.contains("/") && !file.contains("\\") && !file.contains(":") && !file.hasPrefix(".")
    }

    fileprivate static func short(_ value: Double) -> String {
        // %g never traps, however large the number in the file is.
        String(format: "%g", value)
    }
}

private struct ThemeParser {
    var diagnostics: [ThemeDiagnostic] = []

    mutating func warn(_ code: ThemeDiagnostic.Code, path: String, scope: ThemeScope, message: String) {
        diagnostics.append(ThemeDiagnostic(severity: .warning, code: code, path: path, scope: scope, message: message))
    }

    private func join(_ prefix: String, _ segment: String) -> String {
        prefix.isEmpty ? segment : "\(prefix).\(segment)"
    }

    private func sectionTypeMessage(_ prefix: String, _ section: String, suffix: String = "must be an object.") -> String {
        if prefix.isEmpty {
            return "\"\(section)\" \(suffix)"
        }
        return "\(prefix).\(section): \(suffix)"
    }

    private mutating func unknownKeys(_ object: [String: Any], at path: String, scope: ThemeScope, known: Set<String>) {
        for key in ResolvedTheme.sortedKeys(object) where !known.contains(key) {
            let fullPath = join(path, key)
            warn(.unknownKey, path: fullPath, scope: scope, message: "\(fullPath): unknown key.")
        }
    }

    /// A number from `object`, clamped to `range`; nil when missing or not a number.
    private mutating func number(_ object: [String: Any], _ key: String, at path: String, scope: ThemeScope, in range: ClosedRange<Double>) -> Double? {
        guard let value = object[key] else { return nil }
        let fullPath = "\(path).\(key)"
        // JSON true and false bridge to numbers too; 0 and 1 must not be mistaken for them.
        guard let boxed = value as? NSNumber, CFGetTypeID(boxed) != CFBooleanGetTypeID() else {
            warn(.invalidType, path: fullPath, scope: scope, message: "\(fullPath): must be a number.")
            return nil
        }
        let number = boxed.doubleValue
        if !range.contains(number) {
            warn(.outOfRange, path: fullPath, scope: scope,
                 message: "\(fullPath): \(ResolvedTheme.short(number)) is outside \(ResolvedTheme.short(range.lowerBound))–\(ResolvedTheme.short(range.upperBound)), clamped.")
        }
        return min(max(number, range.lowerBound), range.upperBound)
    }

    private mutating func boolean(_ object: [String: Any], _ key: String, at path: String, scope: ThemeScope) -> Bool? {
        guard let value = object[key] else { return nil }
        let fullPath = "\(path).\(key)"
        guard let boxed = value as? NSNumber, CFGetTypeID(boxed) == CFBooleanGetTypeID() else {
            warn(.invalidType, path: fullPath, scope: scope, message: "\(fullPath): must be true or false.")
            return nil
        }
        return boxed.boolValue
    }

    private mutating func paint(_ object: [String: Any], _ key: String, at path: String, scope: ThemeScope) -> BlockBackground.Paint? {
        guard let value = object[key] else { return nil }
        let fullPath = "\(path).\(key)"
        guard let string = value as? String, let paint = BlockBackground.Paint(string) else {
            warn(.invalidPaint, path: fullPath, scope: scope, message: "\(fullPath): use #RRGGBB, #RRGGBBAA or a token name.")
            return nil
        }
        return paint
    }

    private mutating func enumValue<T: RawRepresentable & CaseIterable>(_ object: [String: Any], _ key: String, at path: String, scope: ThemeScope, as _: T.Type) -> T? where T.RawValue == String {
        guard let value = object[key] else { return nil }
        let fullPath = "\(path).\(key)"
        if let string = value as? String, let parsed = T(rawValue: string) {
            return parsed
        }
        let choices = T.allCases.map { "\"\($0.rawValue)\"" }
        let expected: String
        if choices.count <= 1 {
            expected = choices.first ?? ""
        } else {
            expected = "\(choices.dropLast().joined(separator: ", ")) or \(choices.last ?? "")"
        }
        warn(.invalidEnum, path: fullPath, scope: scope, message: "\(fullPath): use \(expected).")
        return nil
    }

    private mutating func parseColors(_ object: [String: Any], section: String, prefix: String, scope: ThemeScope) -> [ThemeToken: RGBA] {
        guard let raw = object[section] else { return [:] }
        let sectionPath = join(prefix, section)
        guard let entries = raw as? [String: Any] else {
            warn(.invalidType, path: sectionPath, scope: scope,
                 message: sectionTypeMessage(prefix, section, suffix: "must be an object of token: color."))
            return [:]
        }
        var result: [ThemeToken: RGBA] = [:]
        for key in ResolvedTheme.sortedKeys(entries) {
            let entryPath = "\(sectionPath).\(key)"
            guard let token = ThemeToken(rawValue: key) else {
                warn(.unknownToken, path: entryPath, scope: scope, message: "\(entryPath): unknown token.")
                continue
            }
            guard let string = entries[key] as? String, let color = RGBA(string) else {
                warn(.invalidColor, path: entryPath, scope: scope, message: "\(entryPath): not a color, use #RRGGBB or #RRGGBBAA.")
                continue
            }
            result[token] = color
        }
        return result
    }

    private mutating func parseFontFamily(_ fonts: [String: Any], key: String, fontsPath: String, scope: ThemeScope,
                                          fontExists: (String) -> Bool) -> String? {
        guard let value = fonts[key] else { return nil }
        let fullPath = "\(fontsPath).\(key)"
        let bad = "\(fullPath): must be a font family name or a list of them."
        if let list = value as? [Any] {
            let names = list.compactMap { $0 as? String }.filter { !$0.isEmpty }
            guard !list.isEmpty, names.count == list.count else {
                warn(.invalidFont, path: fullPath, scope: scope, message: bad)
                return nil
            }
            guard let found = names.first(where: fontExists) else {
                warn(.missingFont, path: fullPath, scope: scope,
                     message: "\(fullPath): none of \(names.map { "\"\($0)\"" }.joined(separator: ", ")) is installed on this computer.")
                return nil
            }
            return found
        }
        guard let name = value as? String, !name.isEmpty else {
            warn(.invalidFont, path: fullPath, scope: scope, message: bad)
            return nil
        }
        guard fontExists(name) else {
            warn(.missingFont, path: fullPath, scope: scope, message: "\(fullPath): \"\(name)\" is not installed on this computer.")
            return nil
        }
        return name
    }

    private mutating func parseReset(_ object: [String: Any], prefix: String, scope: ThemeScope) -> Set<ThemeResetTarget> {
        guard let raw = object["reset"] else { return [] }
        let resetPath = join(prefix, "reset")
        var targets: Set<ThemeResetTarget> = []
        if let string = raw as? String {
            if let target = ThemeResetTarget(rawValue: string) {
                targets.insert(target)
            } else {
                warn(.invalidResetTarget, path: resetPath, scope: scope, message: "\(resetPath): unknown reset target \"\(string)\".")
            }
            return targets
        }
        guard let list = raw as? [Any] else {
            warn(.invalidType, path: resetPath, scope: scope, message: "\(resetPath): must be a reset target or a list of them.")
            return []
        }
        for (index, item) in list.enumerated() {
            let itemPath = "\(resetPath)[\(index)]"
            guard let string = item as? String else {
                warn(.invalidType, path: itemPath, scope: scope, message: "\(itemPath): must be a string.")
                continue
            }
            if let target = ThemeResetTarget(rawValue: string) {
                targets.insert(target)
            } else {
                warn(.invalidResetTarget, path: itemPath, scope: scope, message: "\(itemPath): unknown reset target \"\(string)\".")
            }
        }
        return targets
    }

    mutating func parseStyleLayer(_ object: [String: Any], prefix: String, scope: ThemeScope, allowReset: Bool,
                                  fontExists: (String) -> Bool, imageExists: (String) -> Bool) -> ThemeOverride {
        var patch = ThemeOverride()

        if allowReset {
            let knownScopeKeys: Set<String> = [
                "reset", "colors", "light", "dark", "shape", "fonts", "backgrounds",
                "typography", "spacing", "borders", "effects", "motion", "meters",
            ]
            unknownKeys(object, at: prefix, scope: scope, known: knownScopeKeys)
            patch.resets = parseReset(object, prefix: prefix, scope: scope)
        }

        let shared = parseColors(object, section: "colors", prefix: prefix, scope: scope)
        patch.light = shared.merging(parseColors(object, section: "light", prefix: prefix, scope: scope)) { $1 }
        patch.dark = shared.merging(parseColors(object, section: "dark", prefix: prefix, scope: scope)) { $1 }

        if let raw = object["shape"] {
            let shapePath = join(prefix, "shape")
            if let shape = raw as? [String: Any] {
                unknownKeys(shape, at: shapePath, scope: scope, known: ["radius", "gap", "pill"])
                patch.radius = number(shape, "radius", at: shapePath, scope: scope, in: ResolvedTheme.radiusRange)
                patch.gap = number(shape, "gap", at: shapePath, scope: scope, in: ResolvedTheme.gapRange)
                patch.pill = number(shape, "pill", at: shapePath, scope: scope, in: ResolvedTheme.pillRange)
            } else {
                warn(.invalidType, path: shapePath, scope: scope, message: sectionTypeMessage(prefix, "shape"))
            }
        }

        if let raw = object["fonts"] {
            let fontsPath = join(prefix, "fonts")
            if let fonts = raw as? [String: Any] {
                for key in ResolvedTheme.sortedKeys(fonts) where key != "text" && key != "display" {
                    let fullPath = "\(fontsPath).\(key)"
                    warn(.unknownKey, path: fullPath, scope: scope, message: "\(fullPath): unknown key.")
                }
                patch.textFont = parseFontFamily(fonts, key: "text", fontsPath: fontsPath, scope: scope, fontExists: fontExists)
                patch.displayFont = parseFontFamily(fonts, key: "display", fontsPath: fontsPath, scope: scope, fontExists: fontExists)
            } else {
                warn(.invalidType, path: fontsPath, scope: scope, message: sectionTypeMessage(prefix, "fonts"))
            }
        }

        if let raw = object["backgrounds"] {
            let bgRootPath = join(prefix, "backgrounds")
            if let blocks = raw as? [String: Any] {
                for key in ResolvedTheme.sortedKeys(blocks) {
                    let path = "\(bgRootPath).\(key)"
                    guard let slot = ThemeToken(rawValue: key), let ink = BlockBackground.slots[slot] else {
                        let names = BlockBackground.slots.keys.map(\.rawValue).sorted().joined(separator: ", ")
                        warn(.invalidBackgroundSlot, path: path, scope: scope,
                             message: "\(path): not a block. Use one of \(names).")
                        continue
                    }
                    guard let block = blocks[key] as? [String: Any] else {
                        warn(.invalidType, path: path, scope: scope, message: "\(path): must be an object.")
                        continue
                    }
                    unknownKeys(block, at: path, scope: scope, known: ["gradient", "image", "pattern"])
                    var background = BlockBackground()

                    if let gradient = block["gradient"] as? [String: Any] {
                        let at = "\(path).gradient"
                        unknownKeys(gradient, at: at, scope: scope, known: ["colors", "angle"])
                        let colors = (gradient["colors"] as? [Any] ?? []).compactMap { ($0 as? String).flatMap(BlockBackground.Paint.init) }
                        if colors.count >= 2, colors.count == (gradient["colors"] as? [Any])?.count {
                            background.gradient = .init(colors: colors)
                            if let angle = number(gradient, "angle", at: at, scope: scope, in: -360...360) {
                                background.gradient?.angle = angle
                            }
                        } else {
                            warn(.invalidGradient, path: "\(at).colors", scope: scope,
                                 message: "\(at).colors: needs two or more colors (#RRGGBB or token names).")
                        }
                    } else if block["gradient"] != nil {
                        warn(.invalidType, path: "\(path).gradient", scope: scope, message: "\(path).gradient: must be an object.")
                    }

                    if let image = block["image"] as? [String: Any] {
                        let at = "\(path).image"
                        unknownKeys(image, at: at, scope: scope, known: ["file", "opacity"])
                        if let file = image["file"] as? String, ResolvedTheme.isSafeImageFileName(file) {
                            if imageExists(file) {
                                background.image = .init(file: file)
                                if let opacity = number(image, "opacity", at: at, scope: scope, in: 0...1) {
                                    background.image?.opacity = opacity
                                }
                            } else {
                                warn(.missingImage, path: "\(at).file", scope: scope,
                                     message: "\(at).file: \"\(file)\" isn't in the themes folder.")
                            }
                        } else {
                            warn(.invalidImagePath, path: "\(at).file", scope: scope,
                                 message: "\(at).file: must be the name of a file in the themes folder.")
                        }
                    } else if block["image"] != nil {
                        warn(.invalidType, path: "\(path).image", scope: scope, message: "\(path).image: must be an object.")
                    }

                    if let pattern = block["pattern"] as? [String: Any] {
                        let at = "\(path).pattern"
                        unknownKeys(pattern, at: at, scope: scope, known: ["type", "color", "highlight", "opacity", "spacing", "size", "fade"])
                        if let kind = (pattern["type"] as? String).flatMap(BlockBackground.Pattern.Kind.init) {
                            var result = BlockBackground.Pattern(kind: kind, color: paint(pattern, "color", at: at, scope: scope) ?? .token(ink))
                            result.highlight = paint(pattern, "highlight", at: at, scope: scope)
                            result.opacity = number(pattern, "opacity", at: at, scope: scope, in: 0...1) ?? result.opacity
                            result.spacing = number(pattern, "spacing", at: at, scope: scope, in: 3...64) ?? result.spacing
                            result.size = number(pattern, "size", at: at, scope: scope, in: 0.5...16) ?? result.size
                            if let fade = pattern["fade"] {
                                result.fade = (fade as? String).flatMap(BlockBackground.Pattern.Fade.init)
                                if result.fade == nil {
                                    warn(.invalidEnum, path: "\(at).fade", scope: scope, message: "\(at).fade: use \"top\" or \"bottom\".")
                                }
                            }
                            background.pattern = result
                        } else {
                            let kinds = BlockBackground.Pattern.Kind.allCases.map { "\"\($0.rawValue)\"" }
                            warn(.invalidEnum, path: "\(at).type", scope: scope,
                                 message: "\(at).type: use \(kinds.dropLast().joined(separator: ", ")) or \(kinds.last ?? "").")
                        }
                    } else if block["pattern"] != nil {
                        warn(.invalidType, path: "\(path).pattern", scope: scope, message: "\(path).pattern: must be an object.")
                    }

                    if background != BlockBackground() { patch.backgrounds[slot] = background }
                }
            } else {
                warn(.invalidType, path: bgRootPath, scope: scope, message: sectionTypeMessage(prefix, "backgrounds"))
            }
        }

        if let raw = object["typography"] {
            let at = join(prefix, "typography")
            if let section = raw as? [String: Any] {
                unknownKeys(section, at: at, scope: scope, known: ["scale", "display-scale", "weight", "display-weight", "tabular-numbers"])
                patch.typography.scale = number(section, "scale", at: at, scope: scope, in: ThemeTypography.scaleRange)
                patch.typography.displayScale = number(section, "display-scale", at: at, scope: scope, in: ThemeTypography.displayScaleRange)
                patch.typography.weight = enumValue(section, "weight", at: at, scope: scope, as: ThemeTypography.Weight.self)
                patch.typography.displayWeight = enumValue(section, "display-weight", at: at, scope: scope, as: ThemeTypography.DisplayWeight.self)
                patch.typography.tabularNumbers = boolean(section, "tabular-numbers", at: at, scope: scope)
            } else {
                warn(.invalidType, path: at, scope: scope, message: sectionTypeMessage(prefix, "typography"))
            }
        }

        if let raw = object["spacing"] {
            let at = join(prefix, "spacing")
            if let section = raw as? [String: Any] {
                unknownKeys(section, at: at, scope: scope, known: ["density", "padding", "item-gap"])
                patch.spacing.density = enumValue(section, "density", at: at, scope: scope, as: ThemeSpacing.Density.self)
                patch.spacing.padding = number(section, "padding", at: at, scope: scope, in: ThemeSpacing.paddingRange)
                patch.spacing.itemGap = number(section, "item-gap", at: at, scope: scope, in: ThemeSpacing.itemGapRange)
            } else {
                warn(.invalidType, path: at, scope: scope, message: sectionTypeMessage(prefix, "spacing"))
            }
        }

        if let raw = object["borders"] {
            let at = join(prefix, "borders")
            if let section = raw as? [String: Any] {
                unknownKeys(section, at: at, scope: scope, known: ["width", "style", "color", "opacity"])
                patch.borders.width = number(section, "width", at: at, scope: scope, in: ThemeBorders.widthRange)
                patch.borders.style = enumValue(section, "style", at: at, scope: scope, as: ThemeBorders.Style.self)
                patch.borders.color = paint(section, "color", at: at, scope: scope)
                patch.borders.opacity = number(section, "opacity", at: at, scope: scope, in: ThemeBorders.opacityRange)
            } else {
                warn(.invalidType, path: at, scope: scope, message: sectionTypeMessage(prefix, "borders"))
            }
        }

        if let raw = object["effects"] {
            let at = join(prefix, "effects")
            if let section = raw as? [String: Any] {
                unknownKeys(section, at: at, scope: scope, known: ["shadow", "shadow-radius", "shadow-y", "shadow-opacity", "material", "blur", "opacity"])
                patch.effects.shadow = enumValue(section, "shadow", at: at, scope: scope, as: ThemeEffects.ShadowLevel.self)
                patch.effects.shadowRadius = number(section, "shadow-radius", at: at, scope: scope, in: ThemeEffects.shadowRadiusRange)
                patch.effects.shadowY = number(section, "shadow-y", at: at, scope: scope, in: ThemeEffects.shadowYRange)
                patch.effects.shadowOpacity = number(section, "shadow-opacity", at: at, scope: scope, in: ThemeEffects.shadowOpacityRange)
                patch.effects.material = enumValue(section, "material", at: at, scope: scope, as: ThemeEffects.Material.self)
                patch.effects.blur = number(section, "blur", at: at, scope: scope, in: ThemeEffects.blurRange)
                patch.effects.opacity = number(section, "opacity", at: at, scope: scope, in: ThemeEffects.opacityRange)
            } else {
                warn(.invalidType, path: at, scope: scope, message: sectionTypeMessage(prefix, "effects"))
            }
        }

        if let raw = object["motion"] {
            let at = join(prefix, "motion")
            if let section = raw as? [String: Any] {
                unknownKeys(section, at: at, scope: scope, known: ["preset", "duration-scale", "animated-patterns", "respect-reduce-motion"])
                patch.motion.preset = enumValue(section, "preset", at: at, scope: scope, as: ThemeMotion.Preset.self)
                patch.motion.durationScale = number(section, "duration-scale", at: at, scope: scope, in: ThemeMotion.durationScaleRange)
                patch.motion.animatedPatterns = boolean(section, "animated-patterns", at: at, scope: scope)
                patch.motion.respectReduceMotion = boolean(section, "respect-reduce-motion", at: at, scope: scope)
            } else {
                warn(.invalidType, path: at, scope: scope, message: sectionTypeMessage(prefix, "motion"))
            }
        }

        if let raw = object["meters"] {
            let at = join(prefix, "meters")
            if let section = raw as? [String: Any] {
                unknownKeys(section, at: at, scope: scope, known: ["style", "chart-style", "thickness", "radius", "track-opacity", "show-labels", "fill", "track"])
                patch.meters.style = enumValue(section, "style", at: at, scope: scope, as: ThemeMeters.Style.self)
                patch.meters.chartStyle = enumValue(section, "chart-style", at: at, scope: scope, as: ThemeMeters.ChartStyle.self)
                patch.meters.thickness = number(section, "thickness", at: at, scope: scope, in: ThemeMeters.thicknessRange)
                patch.meters.radius = number(section, "radius", at: at, scope: scope, in: ThemeMeters.radiusRange)
                patch.meters.trackOpacity = number(section, "track-opacity", at: at, scope: scope, in: ThemeMeters.trackOpacityRange)
                patch.meters.showLabels = boolean(section, "show-labels", at: at, scope: scope)
                patch.meters.fill = paint(section, "fill", at: at, scope: scope)
                patch.meters.track = paint(section, "track", at: at, scope: scope)
            } else {
                warn(.invalidType, path: at, scope: scope, message: sectionTypeMessage(prefix, "meters"))
            }
        }

        return patch
    }

    mutating func parseOverrides(_ root: [String: Any], fontExists: (String) -> Bool, imageExists: (String) -> Bool) -> ThemeOverrides {
        var result = ThemeOverrides()
        guard let raw = root["overrides"] else { return result }
        guard let overrides = raw as? [String: Any] else {
            warn(.invalidType, path: "overrides", scope: .global, message: "\"overrides\" must be an object.")
            return result
        }
        unknownKeys(overrides, at: "overrides", scope: .global, known: ["screens", "widget-types", "widget-instances"])

        if let rawScreens = overrides["screens"] {
            if let entries = rawScreens as? [String: Any] {
                for key in ResolvedTheme.sortedKeys(entries) {
                    let path = "overrides.screens.\(key)"
                    let id = ThemeScreenID(key)
                    let scope = ThemeScope.screen(id)
                    guard id.isValid else {
                        warn(.invalidScopeId, path: path, scope: scope,
                             message: "\(path): invalid identifier, must be non-empty without leading/trailing whitespace or control characters.")
                        continue
                    }
                    guard let entry = entries[key] as? [String: Any] else {
                        warn(.invalidType, path: path, scope: scope, message: "\(path): must be an object.")
                        continue
                    }
                    let patch = parseStyleLayer(entry, prefix: path, scope: scope, allowReset: true,
                                                fontExists: fontExists, imageExists: imageExists)
                    if !patch.isEmpty { result.screens[id] = patch }
                }
            } else {
                warn(.invalidType, path: "overrides.screens", scope: .global, message: "overrides.screens: must be an object.")
            }
        }

        if let rawTypes = overrides["widget-types"] {
            if let entries = rawTypes as? [String: Any] {
                for key in ResolvedTheme.sortedKeys(entries) {
                    let path = "overrides.widget-types.\(key)"
                    let id = ThemeWidgetTypeID(key)
                    let scope = ThemeScope.widgetType(id)
                    guard id.isValid else {
                        warn(.invalidScopeId, path: path, scope: scope,
                             message: "\(path): invalid identifier, must be non-empty without leading/trailing whitespace or control characters.")
                        continue
                    }
                    guard let entry = entries[key] as? [String: Any] else {
                        warn(.invalidType, path: path, scope: scope, message: "\(path): must be an object.")
                        continue
                    }
                    let patch = parseStyleLayer(entry, prefix: path, scope: scope, allowReset: true,
                                                fontExists: fontExists, imageExists: imageExists)
                    if !patch.isEmpty { result.widgetTypes[id] = patch }
                }
            } else {
                warn(.invalidType, path: "overrides.widget-types", scope: .global, message: "overrides.widget-types: must be an object.")
            }
        }

        if let rawInstances = overrides["widget-instances"] {
            if let entries = rawInstances as? [String: Any] {
                for key in ResolvedTheme.sortedKeys(entries) {
                    let path = "overrides.widget-instances.\(key)"
                    let id = ThemeWidgetInstanceID(key)
                    let scope = ThemeScope.widgetInstance(id)
                    guard id.isValid else {
                        warn(.invalidScopeId, path: path, scope: scope,
                             message: "\(path): invalid identifier, must be non-empty without leading/trailing whitespace or control characters.")
                        continue
                    }
                    guard let entry = entries[key] as? [String: Any] else {
                        warn(.invalidType, path: path, scope: scope, message: "\(path): must be an object.")
                        continue
                    }
                    let patch = parseStyleLayer(entry, prefix: path, scope: scope, allowReset: true,
                                                fontExists: fontExists, imageExists: imageExists)
                    if !patch.isEmpty { result.widgetInstances[id] = patch }
                }
            } else {
                warn(.invalidType, path: "overrides.widget-instances", scope: .global, message: "overrides.widget-instances: must be an object.")
            }
        }

        return result
    }
}
