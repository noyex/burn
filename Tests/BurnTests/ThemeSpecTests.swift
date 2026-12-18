import Foundation
import Testing
@testable import Burn

struct ThemeSpecTests {
    private func parse(_ json: String, fontExists: (String) -> Bool = { _ in true },
                       imageExists: (String) -> Bool = { _ in true }) -> (theme: ResolvedTheme, issues: [String]) {
        ResolvedTheme.parse(Data(json.utf8), name: "file", fontExists: fontExists, imageExists: imageExists)
    }

    @Test func parsesHexColors() {
        #expect(RGBA("#fff") == RGBA(hex: 0xFFFFFF))
        #expect(RGBA("#D97757") == RGBA(hex: 0xD97757))
        #expect(RGBA("#00000080")?.a == 128.0 / 255)
        #expect(RGBA("D97757") == nil)
        #expect(RGBA("#GGGGGG") == nil)
        #expect(RGBA("#12345") == nil)
        #expect(RGBA(hex: 0x000000, alpha: 0.4).hex == "#00000066")
    }

    @Test func emptyThemeIsTheBuiltInLook() {
        let (theme, issues) = parse("{}")
        #expect(issues.isEmpty)
        for token in ThemeToken.allCases {
            #expect(theme.color(token, dark: false) == token.standard(dark: false))
            #expect(theme.color(token, dark: true) == token.standard(dark: true))
        }
        #expect(theme.radius == 14)
        #expect(theme.gap == 6)
        #expect(theme.textFont == nil)
    }

    @Test func appearanceOverridesSharedColors() {
        let (theme, issues) = parse(##"{"name": "T", "colors": {"base": "#111111"}, "dark": {"base": "#222222"}}"##)
        #expect(issues.isEmpty)
        #expect(theme.name == "T")
        #expect(theme.color(.base, dark: false) == RGBA(hex: 0x111111))
        #expect(theme.color(.base, dark: true) == RGBA(hex: 0x222222))
        // Untouched tokens keep the built-in value.
        #expect(theme.color(.text, dark: true) == ThemeToken.text.standard(dark: true))
    }

    @Test func derivesInkForAChangedFill() {
        let (theme, _) = parse(##"{"colors": {"coral": "#101010", "accent": "#F0F0F0", "sky": "#000000", "sky-ink": "#00FF00"}}"##)
        #expect(theme.color(.coralInk, dark: false) == RGBA(hex: 0xFFFFFF))
        #expect(theme.color(.accentInk, dark: true) == RGBA(hex: 0x141414))
        #expect(theme.color(.skyInk, dark: false) == RGBA(hex: 0x00FF00))
        // A fill the theme leaves alone keeps its designed ink.
        #expect(theme.color(.lavenderInk, dark: false) == ThemeToken.lavenderInk.standard(dark: false))
    }

    @Test func reportsWhatItSkips() {
        let (theme, issues) = parse(##"""
        {"extra": 1, "colors": {"nope": "#000000", "base": "red"},
         "shape": {"radius": 99, "gap": "wide", "pill": true}, "fonts": {"text": "Missing Sans", "display": "Real"}}
        """##) { $0 == "Real" }
        #expect(issues.count == 7)
        #expect(theme.color(.base, dark: false) == ThemeToken.base.standard(dark: false))
        #expect(theme.radius == 24)
        #expect(theme.gap == 6)
        #expect(theme.textFont == nil)
        #expect(theme.displayFont == "Real")
    }

    @Test func parsesBlockBackgrounds() {
        let (theme, issues) = parse(##"""
        {"shape": {"radius": 0, "pill": 0},
         "backgrounds": {
           "accent": {"gradient": {"colors": ["#7C5CFF", "coral"], "angle": 135},
                      "pattern": {"type": "dots", "spacing": 4, "fade": "bottom"}},
           "surface": {"image": {"file": "bg.png", "opacity": 0.5}}}}
        """##)
        #expect(issues.isEmpty)
        #expect(theme.pill == 0)
        let accent = theme.backgrounds[.accent]
        #expect(accent?.gradient == .init(colors: [.color(RGBA(hex: 0x7C5CFF)), .token(.coral)], angle: 135))
        // A pattern without a color takes the block's ink.
        #expect(accent?.pattern == .init(kind: .dots, color: .token(.accentInk), spacing: 4, fade: .bottom))
        #expect(theme.backgrounds[.surface]?.image == .init(file: "bg.png", opacity: 0.5))
    }

    @Test func parsesAnimatedPatterns() {
        let (theme, issues) = parse(##"""
        {"backgrounds": {
           "coral": {"pattern": {"type": "wave", "color": "#FFFFFF", "highlight": "#FF6A3D", "spacing": 7}},
           "mono": {"pattern": {"type": "level", "highlight": "text"}},
           "sky": {"pattern": {"type": "rain", "highlight": "#nope"}}}}
        """##)
        #expect(issues == ["backgrounds.sky.pattern.highlight: use #RRGGBB, #RRGGBBAA or a token name."])
        let wave = theme.backgrounds[.coral]?.pattern
        #expect(wave == .init(kind: .wave, color: .color(RGBA(hex: 0xFFFFFF)), highlight: .color(RGBA(hex: 0xFF6A3D)), spacing: 7))
        #expect(wave?.kind.isAnimated == true)
        #expect(theme.backgrounds[.mono]?.pattern?.highlight == .token(.text))
        // A bad highlight drops only the highlight, the rain still falls in the block's ink.
        #expect(theme.backgrounds[.sky]?.pattern == .init(kind: .rain, color: .token(.skyInk)))
        #expect(BlockBackground.Pattern.Kind.dots.isAnimated == false)
    }

    @Test func skipsBackgroundsItCannotDraw() {
        let (theme, issues) = parse(##"""
        {"backgrounds": {
           "text": {"pattern": {"type": "dots"}},
           "accent": {"gradient": {"colors": ["#7C5CFF"]}, "pattern": {"type": "zigzag"},
                      "image": {"file": "../secret.png"}},
           "coral": {"image": {"file": "missing.png"}}}}
        """##, imageExists: { _ in false })
        #expect(issues.count == 5)
        #expect(theme.backgrounds.isEmpty)
    }

    @Test func hugeNumbersAreClampedNotFatal() {
        let (theme, issues) = parse(##"{"shape": {"radius": 1e30, "gap": -1e30}}"##)
        #expect(issues.count == 2)
        #expect(theme.radius == 24)
        #expect(theme.gap == 2)
    }

    @Test func systemTokensCannotPaintABackground() {
        let (theme, issues) = parse(##"{"backgrounds": {"accent": {"gradient": {"colors": ["menubar-warn", "#000000"]}}}}"##)
        #expect(issues.count == 1)
        #expect(theme.backgrounds.isEmpty)
    }

    @Test func brokenJSONFallsBackToTheBuiltInLook() {
        let (theme, issues) = parse("{ not json")
        #expect(issues.count == 1)
        #expect(theme.color(.base, dark: false) == ThemeToken.base.standard(dark: false))
    }

    @Test func displayFontFollowsTextFont() {
        let (theme, _) = parse(##"{"fonts": {"text": "Avenir Next"}}"##)
        #expect(theme.displayFont == "Avenir Next")
    }

    @Test func fontListUsesFirstInstalled() {
        let (theme, issues) = parse(##"{"fonts": {"text": ["Nope", "Second", "Third"], "display": ["Third"]}}"##) { $0 == "Second" || $0 == "Third" }
        #expect(issues.isEmpty)
        #expect(theme.textFont == "Second")
        #expect(theme.displayFont == "Third")
    }

    @Test func fontListWithNoneInstalled() {
        let (theme, issues) = parse(##"{"fonts": {"text": ["A", "B"]}}"##) { _ in false }
        #expect(issues == ["fonts.text: none of \"A\", \"B\" is installed on this computer."])
        #expect(theme.textFont == nil)
    }

    @Test func fontBadShapes() {
        for bad in ["5", "\"\"", "[]", "[1]", "[\"A\", \"\"]", "[\"A\", 2]", "true"] {
            let (theme, issues) = parse("{\"fonts\": {\"text\": \(bad)}}")
            #expect(issues == ["fonts.text: must be a font family name or a list of them."], "\(bad): \(issues)")
            #expect(theme.textFont == nil)
        }
    }

    @Test func builtInThemesHaveNoProblems() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let files = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("assets/Themes"), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        #expect(!files.isEmpty)
        for file in files {
            let (theme, issues) = ResolvedTheme.parse(try Data(contentsOf: file), name: "")
            #expect(issues.isEmpty, "\(file.lastPathComponent): \(issues)")
            #expect(!theme.name.isEmpty, "\(file.lastPathComponent) needs a name")
        }
    }

    /// The guide in the user's themes folder is how agents learn the format: a token missing
    /// from it can't be themed in practice.
    @Test func guideDocumentsEveryToken() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let guide = try String(contentsOf: root.appendingPathComponent("docs/themes.md"), encoding: .utf8)
        for token in ThemeToken.allCases {
            let light = token.standard(dark: false)?.hex ?? "system"
            let dark = token.standard(dark: true)?.hex ?? "system"
            let row = "| `\(token.rawValue)` | `\(light)` | `\(dark)` |"
            #expect(guide.contains(row), "docs/themes.md needs the row: \(row)")
        }
    }

    @Test func sharedFixturesMatchManifest() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let fixtureDir = root.appendingPathComponent("Tests/Fixtures/Themes")
        let manifestData = try Data(contentsOf: fixtureDir.appendingPathComponent("manifest.json"))
        let manifest = try #require(try JSONSerialization.jsonObject(with: manifestData) as? [String: Any])
        let installedFonts = Set(manifest["installedFonts"] as? [String] ?? [])
        let existingImages = Set(manifest["existingImages"] as? [String] ?? [])
        let cases = try #require(manifest["cases"] as? [[String: Any]])
        #expect(!cases.isEmpty)

        func formatScope(_ scope: ThemeScope) -> String {
            switch scope {
            case .global: "global"
            case let .screen(id): "screen:\(id.rawValue)"
            case let .widgetType(id): "widget-type:\(id.rawValue)"
            case let .widgetInstance(id): "widget-instance:\(id.rawValue)"
            }
        }

        func formatOrigin(_ origin: ThemeValueOrigin) -> String {
            switch origin {
            case .builtIn: "built-in"
            case let .scope(scope): formatScope(scope)
            }
        }

        func lookupOrigin(_ origins: ThemeValueOrigins, key: String) -> String? {
            switch key {
            case "shape.radius": return formatOrigin(origins.radius)
            case "shape.gap": return formatOrigin(origins.gap)
            case "shape.pill": return formatOrigin(origins.pill)
            case "fonts.text": return formatOrigin(origins.textFont)
            case "fonts.display": return formatOrigin(origins.displayFont)
            case "typography.scale": return formatOrigin(origins.typography.scale)
            case "typography.display-scale": return formatOrigin(origins.typography.displayScale)
            case "typography.weight": return formatOrigin(origins.typography.weight)
            case "typography.display-weight": return formatOrigin(origins.typography.displayWeight)
            case "typography.tabular-numbers": return formatOrigin(origins.typography.tabularNumbers)
            case "spacing.density": return formatOrigin(origins.spacing.density)
            case "spacing.padding": return formatOrigin(origins.spacing.padding)
            case "spacing.item-gap": return formatOrigin(origins.spacing.itemGap)
            case "borders.width": return formatOrigin(origins.borders.width)
            case "borders.style": return formatOrigin(origins.borders.style)
            case "borders.color": return formatOrigin(origins.borders.color)
            case "borders.opacity": return formatOrigin(origins.borders.opacity)
            case "effects.shadow": return formatOrigin(origins.effects.shadow)
            case "effects.material": return formatOrigin(origins.effects.material)
            case "motion.preset": return formatOrigin(origins.motion.preset)
            case "meters.style": return formatOrigin(origins.meters.style)
            case "meters.chart-style": return formatOrigin(origins.meters.chartStyle)
            case "meters.thickness": return formatOrigin(origins.meters.thickness)
            case "meters.fill": return formatOrigin(origins.meters.fill)
            default:
                let parts = key.split(separator: ".").map(String.init)
                if parts.count == 2, let token = ThemeToken(rawValue: parts[1]) {
                    if parts[0] == "light" { return formatOrigin(origins.color(token, dark: false)) }
                    if parts[0] == "dark" { return formatOrigin(origins.color(token, dark: true)) }
                }
                if parts.count == 3, parts[0] == "backgrounds", let slot = ThemeToken(rawValue: parts[1]) {
                    let bg = origins.backgrounds[slot] ?? ThemeValueOrigins.BackgroundOrigins()
                    switch parts[2] {
                    case "gradient": return formatOrigin(bg.gradient)
                    case "image": return formatOrigin(bg.image)
                    case "pattern": return formatOrigin(bg.pattern)
                    default: return nil
                    }
                }
                return nil
            }
        }

        for testCase in cases {
            let file = try #require(testCase["file"] as? String)
            let data = try Data(contentsOf: fixtureDir.appendingPathComponent(file))
            let result = ResolvedTheme.parseWithDiagnostics(
                data,
                name: "fallback",
                fontExists: { installedFonts.contains($0) },
                imageExists: { existingImages.contains($0) }
            )

            #expect(result.theme.name == (testCase["name"] as? String), "\(file) name")

            let expectedDiagnostics = testCase["diagnostics"] as? [[String: String]] ?? []
            #expect(result.diagnostics.count == expectedDiagnostics.count, "\(file) diagnostics count: \(result.issues)")
            for (index, expected) in expectedDiagnostics.enumerated() where index < result.diagnostics.count {
                let actual = result.diagnostics[index]
                #expect(actual.severity.rawValue == expected["severity"], "\(file) diag[\(index)] severity")
                #expect(actual.code.rawValue == expected["code"], "\(file) diag[\(index)] code")
                #expect(actual.path == expected["path"], "\(file) diag[\(index)] path")
                #expect(formatScope(actual.scope) == expected["scope"], "\(file) diag[\(index)] scope")
                #expect(actual.message == expected["message"], "\(file) diag[\(index)] message")
            }

            let queries = testCase["queries"] as? [[String: Any]] ?? []
            for (qIndex, query) in queries.enumerated() {
                let ctxObj = query["context"] as? [String: String] ?? [:]
                let context = ThemeScopeContext(
                    screen: ctxObj["screen"].map { ThemeScreenID($0) },
                    widgetType: ctxObj["widgetType"].map { ThemeWidgetTypeID($0) },
                    widgetInstance: ctxObj["widgetInstance"].map { ThemeWidgetInstanceID($0) }
                )
                let resolution = result.theme.resolution(for: context)
                let resolved = resolution.theme
                let label = "\(file) query[\(qIndex)]"
                #expect(resolved.overrides.isEmpty, "\(label) flattened overrides must be empty")

                let expectObj = try #require(query["expect"] as? [String: Any])

                if let lightColors = expectObj["lightColors"] as? [String: String] {
                    for (tokenKey, hex) in lightColors {
                        let token = try #require(ThemeToken(rawValue: tokenKey))
                        #expect(resolved.color(token, dark: false)?.hex == hex, "\(label) light.\(tokenKey)")
                    }
                }
                if let darkColors = expectObj["darkColors"] as? [String: String] {
                    for (tokenKey, hex) in darkColors {
                        let token = try #require(ThemeToken(rawValue: tokenKey))
                        #expect(resolved.color(token, dark: true)?.hex == hex, "\(label) dark.\(tokenKey)")
                    }
                }
                if let shape = expectObj["shape"] as? [String: Double] {
                    #expect(resolved.radius == shape["radius"], "\(label) radius")
                    #expect(resolved.gap == shape["gap"], "\(label) gap")
                    #expect(resolved.pill == shape["pill"], "\(label) pill")
                }
                if let fonts = expectObj["fonts"] as? [String: Any] {
                    #expect(resolved.textFont == (fonts["text"] as? String), "\(label) fonts.text")
                    #expect(resolved.displayFont == (fonts["display"] as? String), "\(label) fonts.display")
                }
                if let bgs = expectObj["backgrounds"] as? [String: Any] {
                    for (slotKey, rawBg) in bgs {
                        let slot = try #require(ThemeToken(rawValue: slotKey))
                        if rawBg is NSNull {
                            #expect(resolved.backgrounds[slot] == nil, "\(label) backgrounds.\(slotKey) nil")
                        } else if let bgExpect = rawBg as? [String: Any] {
                            let bg = try #require(resolved.backgrounds[slot], "\(label) backgrounds.\(slotKey)")
                            #expect((bg.gradient != nil) == (bgExpect["hasGradient"] as? Bool), "\(label) \(slotKey).gradient")
                            #expect((bg.image != nil) == (bgExpect["hasImage"] as? Bool), "\(label) \(slotKey).image")
                            #expect(bg.pattern?.kind.rawValue == (bgExpect["patternType"] as? String), "\(label) \(slotKey).pattern")
                        }
                    }
                }
                if let typo = expectObj["typography"] as? [String: Any] {
                    #expect(resolved.typography.scale == (typo["scale"] as? NSNumber)?.doubleValue, "\(label) typography.scale")
                    #expect(resolved.typography.displayScale == (typo["displayScale"] as? NSNumber)?.doubleValue, "\(label) typography.displayScale")
                    #expect(resolved.typography.weight.rawValue == (typo["weight"] as? String), "\(label) typography.weight")
                    #expect(resolved.typography.displayWeight.rawValue == (typo["displayWeight"] as? String), "\(label) typography.displayWeight")
                    #expect(resolved.typography.tabularNumbers == (typo["tabularNumbers"] as? Bool), "\(label) typography.tabularNumbers")
                }
                if let spacing = expectObj["spacing"] as? [String: Any] {
                    #expect(resolved.spacing.density.rawValue == (spacing["density"] as? String), "\(label) spacing.density")
                    #expect(resolved.spacing.padding == (spacing["padding"] as? NSNumber)?.doubleValue, "\(label) spacing.padding")
                    #expect(resolved.spacing.itemGap == (spacing["itemGap"] as? NSNumber)?.doubleValue, "\(label) spacing.itemGap")
                }
                if let borders = expectObj["borders"] as? [String: Any] {
                    #expect(resolved.borders.width == (borders["width"] as? NSNumber)?.doubleValue, "\(label) borders.width")
                    #expect(resolved.borders.style.rawValue == (borders["style"] as? String), "\(label) borders.style")
                    #expect(resolved.borders.opacity == (borders["opacity"] as? NSNumber)?.doubleValue, "\(label) borders.opacity")
                }
                if let effects = expectObj["effects"] as? [String: Any] {
                    #expect(resolved.effects.shadow.rawValue == (effects["shadow"] as? String), "\(label) effects.shadow")
                    #expect(resolved.effects.shadowRadius == (effects["shadowRadius"] as? NSNumber)?.doubleValue, "\(label) effects.shadowRadius")
                    #expect(resolved.effects.shadowY == (effects["shadowY"] as? NSNumber)?.doubleValue, "\(label) effects.shadowY")
                    #expect(resolved.effects.shadowOpacity == (effects["shadowOpacity"] as? NSNumber)?.doubleValue, "\(label) effects.shadowOpacity")
                    #expect(resolved.effects.material.rawValue == (effects["material"] as? String), "\(label) effects.material")
                    #expect(resolved.effects.blur == (effects["blur"] as? NSNumber)?.doubleValue, "\(label) effects.blur")
                    #expect(resolved.effects.opacity == (effects["opacity"] as? NSNumber)?.doubleValue, "\(label) effects.opacity")
                }
                if let motion = expectObj["motion"] as? [String: Any] {
                    #expect(resolved.motion.preset.rawValue == (motion["preset"] as? String), "\(label) motion.preset")
                    #expect(resolved.motion.durationScale == (motion["durationScale"] as? NSNumber)?.doubleValue, "\(label) motion.durationScale")
                    #expect(resolved.motion.animatedPatterns == (motion["animatedPatterns"] as? Bool), "\(label) motion.animatedPatterns")
                    #expect(resolved.motion.respectReduceMotion == (motion["respectReduceMotion"] as? Bool), "\(label) motion.respectReduceMotion")
                }
                if let meters = expectObj["meters"] as? [String: Any] {
                    #expect(resolved.meters.style.rawValue == (meters["style"] as? String), "\(label) meters.style")
                    #expect(resolved.meters.chartStyle.rawValue == (meters["chartStyle"] as? String), "\(label) meters.chartStyle")
                    #expect(resolved.meters.thickness == (meters["thickness"] as? NSNumber)?.doubleValue, "\(label) meters.thickness")
                    #expect(resolved.meters.radius == (meters["radius"] as? NSNumber)?.doubleValue, "\(label) meters.radius")
                    #expect(resolved.meters.trackOpacity == (meters["trackOpacity"] as? NSNumber)?.doubleValue, "\(label) meters.trackOpacity")
                    #expect(resolved.meters.showLabels == (meters["showLabels"] as? Bool), "\(label) meters.showLabels")
                }
                if let originChecks = expectObj["origins"] as? [String: String] {
                    for (originKey, expectedOrigin) in originChecks {
                        let actualOrigin = try #require(lookupOrigin(resolution.origins, key: originKey), "\(label) unknown origin key \(originKey)")
                        #expect(actualOrigin == expectedOrigin, "\(label) origin \(originKey)")
                    }
                }
            }
        }
    }

    @Test func programmaticOverridesResetsAndValidation() {
        #expect(ThemeScreenID("dashboard.main").isValid)
        #expect(ThemeWidgetTypeID("provider-card").isValid)
        #expect(ThemeWidgetInstanceID("550e8400-e29b-41d4-a716-446655440000").isValid)
        #expect(!ThemeScreenID("").isValid)
        #expect(!ThemeScreenID("  leading").isValid)
        #expect(!ThemeWidgetInstanceID("line\nbreak").isValid)

        // Opaque identifiers encode and decode as bare JSON strings (matching Rust #[serde(transparent)]).
        let encoded = try? JSONEncoder().encode(ThemeScreenID("dashboard.main"))
        #expect(encoded.flatMap { String(data: $0, encoding: .utf8) } == "\"dashboard.main\"")
        let decoded = encoded.flatMap { try? JSONDecoder().decode(ThemeScreenID.self, from: $0) }
        #expect(decoded == ThemeScreenID("dashboard.main"))

        var base = ResolvedTheme.standard
        base.radius = 18
        var screenPatch = ThemeOverride()
        screenPatch.radius = 10
        screenPatch.spacing.padding = 8
        let screenScope = ThemeScope.screen("dash")
        let widgetScope = ThemeScope.widgetInstance("w-1")

        let withScreen = base.settingOverride(screenPatch, for: screenScope)
        #expect(withScreen.override(for: screenScope) == screenPatch)
        #expect(withScreen.resolved(screen: "dash").radius == 10)
        #expect(withScreen.resolved(screen: "dash").spacing.padding == 8)

        // Resetting a single field restores built-in default while keeping parent scope's other overrides.
        let withReset = withScreen.resetting([.shapeRadius], in: widgetScope)
        let resolvedWidget = withReset.resolved(screen: "dash", widgetInstance: "w-1")
        #expect(resolvedWidget.radius == 14)
        #expect(resolvedWidget.spacing.padding == 8)

        // Clearing the widget override restores inheritance from the screen scope.
        let cleared = withReset.settingOverride(nil, for: widgetScope)
        #expect(cleared.override(for: widgetScope) == nil)
        #expect(cleared.resolved(screen: "dash", widgetInstance: "w-1").radius == 10)

        // Validation catches programmatic out-of-range values and invalid scope identifiers.
        var invalid = ResolvedTheme.standard
        invalid.radius = 50
        invalid.effects.opacity = 0.05
        var badOverride = ThemeOverride()
        badOverride.borders.width = 9
        invalid = invalid.settingOverride(badOverride, for: .screen(" bad "))
        let diags = invalid.validate()
        #expect(diags.map(\.code) == [.outOfRange, .outOfRange, .invalidScopeId, .outOfRange])
    }

    @Test func resetTargetsRoundTrip() {
        let samples = [
            "all", "colors", "light", "dark", "colors.accent", "light.base", "dark.neutral-hover",
            "shape", "shape.radius", "shape.gap", "shape.pill",
            "fonts", "fonts.text", "fonts.display",
            "backgrounds", "backgrounds.coral", "backgrounds.coral.gradient", "backgrounds.coral.image", "backgrounds.coral.pattern",
            "typography", "typography.scale", "typography.display-scale", "typography.weight", "typography.display-weight", "typography.tabular-numbers",
            "spacing", "spacing.density", "spacing.padding", "spacing.item-gap",
            "borders", "borders.width", "borders.style", "borders.color", "borders.opacity",
            "effects", "effects.shadow", "effects.shadow-radius", "effects.shadow-y", "effects.shadow-opacity", "effects.material", "effects.blur", "effects.opacity",
            "motion", "motion.preset", "motion.duration-scale", "motion.animated-patterns", "motion.respect-reduce-motion",
            "meters", "meters.style", "meters.chart-style", "meters.thickness", "meters.radius", "meters.track-opacity", "meters.show-labels", "meters.fill", "meters.track",
        ]
        for raw in samples {
            let parsed = ThemeResetTarget(rawValue: raw)
            #expect(parsed?.rawValue == raw, "\(raw)")
        }
        #expect(ThemeResetTarget(rawValue: "backgrounds.text") == nil)
        #expect(ThemeResetTarget(rawValue: "colors.nope") == nil)
        #expect(ThemeResetTarget(rawValue: "shape.nope") == nil)
    }
}
