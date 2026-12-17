import CoreGraphics
import Foundation
import Testing
@testable import Burn

@MainActor
struct ThemeStudioTests {
    private func draft(_ json: String) -> ThemeDraft {
        ThemeDraft(sourceID: "test", data: Data(json.utf8), directory: nil, fallbackName: "test")
    }

    private func object(_ draft: ThemeDraft) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: draft.data) as? [String: Any]) ?? [:]
    }

    @Test func keepsKeysTheEditorDoesNotKnow() {
        let d = draft(##"{"name": "Mine", "x-note": "kept", "colors": {"accent": "#112233"}}"##)
        d.set(["shape", "radius"], to: 4, in: .global)
        let saved = object(d)
        #expect(saved["x-note"] as? String == "kept")
        #expect((saved["colors"] as? [String: Any])?["accent"] as? String == "#112233")
        #expect(d.look.radius == 4)
    }

    @Test func editsLandInTheirScope() {
        let d = draft("{}")
        d.set(["shape", "radius"], to: 2, in: .widgetType(.providerCard))
        #expect(d.look.radius == 14)
        let card = d.look.resolved(for: .init(screen: .usage, widgetType: .providerCard))
        #expect(card.radius == 2)
        #expect(d.isSet(["shape", "radius"], in: .widgetType(.providerCard)))
        #expect(!d.isSet(["shape", "radius"], in: .global))
        #expect(d.scopesInFile == [.widgetType(.providerCard)])
    }

    @Test func scopeIdsWithDotsStayOneKey() {
        let d = draft("{}")
        d.set(["shape", "gap"], to: 3, in: .widgetInstance("cell.1"))
        let instances = (object(d)["overrides"] as? [String: Any])?["widget-instances"] as? [String: Any]
        #expect(instances?["cell.1"] != nil)
        #expect(d.look.resolved(widgetInstance: "cell.1").gap == 3)
    }

    @Test func resetDropsTheKeyAndEmptyParents() {
        let d = draft("{}")
        d.set(["effects", "shadow"], to: "strong", in: .screen(.dashboard))
        d.reset([["effects", "shadow"]], in: .screen(.dashboard))
        #expect(object(d)["overrides"] == nil)
        d.set(["shape", "radius"], to: 3, in: .screen(.usage))
        d.set(["shape", "gap"], to: 3, in: .screen(.usage))
        d.resetScope(.screen(.usage))
        #expect(object(d)["overrides"] == nil)
    }

    @Test func undoAndRedoWalkTheHistory() {
        let d = draft("{}")
        d.set(["shape", "radius"], to: 2, in: .global)
        d.set(["shape", "radius"], to: 8, in: .global)
        d.undo()
        #expect(d.look.radius == 2)
        d.undo()
        #expect(d.look.radius == 14)
        #expect(!d.canUndo)
        d.redo()
        #expect(d.look.radius == 2)
    }

    @Test func aSliderDragIsOneUndoStep() {
        let d = draft("{}")
        for value in stride(from: 2.0, through: 20, by: 2) {
            d.set(["shape", "radius"], to: value, in: .global, continuous: true)
        }
        d.undo()
        #expect(d.look.radius == 14)
    }

    @Test func savedFileParsesToTheSameLook() {
        let d = draft(#"{"overrides": {"screens": {"usage": {"meters": {"style": "ring"}}}}}"#)
        d.set(["meters", "chart-style"], to: "area", in: .global)
        d.rename("Night Shift")
        let reparsed = ResolvedTheme.parse(d.data, name: "x").theme
        #expect(reparsed == d.look)
        #expect(reparsed.name == "Night Shift")
    }

    @Test func freeNameNeverReusesAFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(ThemeStore.freeName(for: "Night Shift!", in: dir) == "night-shift")
        try Data("{}".utf8).write(to: dir.appendingPathComponent("night-shift.json"))
        #expect(ThemeStore.freeName(for: "Night Shift", in: dir) == "night-shift-2")
        #expect(ThemeStore.freeName(for: "   ", in: dir) == "theme")
    }

    @Test func imageNamesCannotLeaveTheFolder() {
        #expect(ThemeStore.isPlainFileName("sky.png"))
        #expect(!ThemeStore.isPlainFileName("../sky.png"))
        #expect(!ThemeStore.isPlainFileName(".hidden.png"))
        #expect(!ThemeStore.isPlainFileName("a/b.png"))
    }

    // MARK: Palette

    @Test func contrastMatchesWCAG() {
        #expect(abs(ThemePalette.contrast(RGBA(hex: 0x000000), RGBA(hex: 0xFFFFFF)) - 21) < 0.01)
        #expect(ThemePalette.contrast(RGBA(hex: 0x777777), RGBA(hex: 0x777777)) == 1)
    }

    @Test func builtInLookHasNoContrastWarnings() {
        #expect(ThemePalette.warnings(.standard).isEmpty)
    }

    @Test func flagsUnreadableInk() {
        let d = draft(##"{"colors": {"accent": "#FFFFFF", "accent-ink": "#EEEEEE"}}"##)
        let warnings = ThemePalette.warnings(d.look)
        #expect(warnings.contains { $0.fill == .accent && $0.ink == .accentInk })
    }

    @Test func hslRoundTrips() {
        for hex: UInt32 in [0xD97757, 0x1C1A17, 0xB4DDF7, 0x808080] {
            let c = RGBA(hex: hex)
            let hsl = c.hsl
            #expect(RGBA(h: hsl.h, s: hsl.s, l: hsl.l).distance(to: c) < 0.005)
        }
    }

    @Test func extractsTheColorsOfAPicture() throws {
        let width = 20, height = 10
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                // Left half coral, right half blue.
                (pixels[i], pixels[i + 1], pixels[i + 2]) = x < width / 2 ? (0xD9, 0x77, 0x57) : (0x30, 0x80, 0xE0)
            }
        }
        let context = try #require(CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage())
        let palette = ThemePalette.extract(from: image, count: 4)
        #expect(palette.contains { $0.distance(to: RGBA(hex: 0xD97757)) < 0.08 })
        #expect(palette.contains { $0.distance(to: RGBA(hex: 0x3080E0)) < 0.08 })
    }

    @Test func shuffleLeavesLockedFillsAlone() {
        var rng = SystemRandomNumberGenerator()
        let palette = [RGBA(hex: 0x112233), RGBA(hex: 0x445566)]
        let dealt = ThemePalette.shuffle(palette, locked: [.accent, .coral], using: &rng)
        #expect(dealt[.accent] == nil)
        #expect(dealt[.coral] == nil)
        #expect(dealt[.sky] != nil)
        #expect(dealt.values.allSatisfy { palette.contains($0) })
    }

    @Test func darkVariantFlipsSurfacesAndDropsInks() {
        let light: [ThemeToken: RGBA] = [.base: RGBA(hex: 0xF7F5F2), .text: RGBA(hex: 0x1C1A17),
                                         .accent: RGBA(hex: 0xDFF26B), .accentInk: RGBA(hex: 0x1A1D06)]
        let dark = ThemePalette.variant(of: light, toDark: true)
        #expect(dark[.base].map { !$0.isLight } == true)
        #expect(dark[.text].map(\.isLight) == true)
        #expect(dark[.accentInk] == nil)
        #expect(dark[.accent] != nil)
    }

    // MARK: Studio edits

    @Test func resettingOneAppearanceKeepsTheOther() {
        let d = draft(##"{"colors": {"base": "#101010"}}"##)
        d.resetColor(.base, dark: false, in: .global)
        let saved = object(d)
        #expect((saved["colors"] as? [String: Any])?["base"] == nil)
        #expect((saved["dark"] as? [String: Any])?["base"] as? String == "#101010")
        #expect(d.look.color(.base, dark: false) == ThemeToken.base.standard(dark: false))
    }

    @Test func dealtFillsGetReadableInkAgain() {
        let d = draft(##"{"colors": {"coral-ink": "#FFFFFF"}, "dark": {"coral": "#000000"}}"##)
        d.applyFills([.coral: RGBA(hex: 0xF5F5F0)], in: .global)
        let saved = object(d)
        #expect((saved["colors"] as? [String: Any])?["coral-ink"] == nil)
        #expect(saved["dark"] == nil)
        let ink = d.look.color(.coralInk, dark: true)
        #expect(ink.map { !$0.isLight } == true)
    }

    @Test func nightVariantIsWrittenToTheNightSide() {
        let d = draft("{}")
        d.applyVariant(toDark: true, in: .global)
        let night = object(d)["dark"] as? [String: Any]
        #expect(night?["base"] != nil)
        #expect(object(d)["light"] == nil)
        #expect(d.look.color(.base, dark: true).map { !$0.isLight } == true)
    }

    @Test func readableInkPassesAndKeepsItsHue() {
        let fill = RGBA(hex: 0xF2EFEA)
        let ink = RGBA(hex: 0xC9A27A)
        let fixed = ThemePalette.readable(ink, on: fill, floor: 4.5)
        #expect(ThemePalette.contrast(fill, fixed) >= 4.5)
        #expect(abs(fixed.hsl.h - ink.hsl.h) < 0.02)
    }

    @Test func fixAllClearsWarningsInOneStep() {
        let d = draft(##"{"light": {"neutral": "#B0B0B0", "text": "#888888", "accent": "#FFFFFF", "accent-ink": "#F0F0F0"}}"##)
        #expect(!ThemePalette.warnings(d.look).isEmpty)
        d.fixAll(in: .global)
        #expect(ThemePalette.warnings(d.look).isEmpty)
        d.undo()
        #expect(!ThemePalette.warnings(d.look).isEmpty)
    }

    @Test func turningOffAnInheritedPatternResetsItInTheScope() {
        let d = draft(##"{"backgrounds": {"coral": {"pattern": {"type": "dots"}}}}"##)
        let scope = ThemeScope.widgetType(.providerCard)
        d.turnOff(["backgrounds", "coral", "pattern"], resetTarget: "backgrounds.coral.pattern", in: scope) {
            $0.backgrounds[.coral]?.pattern != nil
        }
        #expect(d.look.resolved(for: scope.context).backgrounds[.coral]?.pattern == nil)
        #expect(d.look.backgrounds[.coral]?.pattern != nil)
        #expect(d.value(["reset"], in: scope) as? [String] == ["backgrounds.coral.pattern"])
    }

    @Test func writingANewThemeNeverReplacesFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: source)
        }
        let mine = Data(#"{"name": "Mine"}"#.utf8)
        try mine.write(to: dir.appendingPathComponent("night.json"))
        try Data("theirs".utf8).write(to: dir.appendingPathComponent("sky.png"))
        try Data("picked".utf8).write(to: source.appendingPathComponent("sky.png"))

        let d = ThemeDraft(sourceID: nil, data: nil, directory: nil, fallbackName: "x", name: "Night")
        let file = d.addImage(source.appendingPathComponent("sky.png"))
        d.set(["backgrounds", "accent", "image", "file"], to: file, in: .global)
        let name = try ThemeStore.write(d, into: dir)

        #expect(name == "night-2")
        #expect(try Data(contentsOf: dir.appendingPathComponent("night.json")) == mine)
        #expect(try Data(contentsOf: dir.appendingPathComponent("sky.png")) == Data("theirs".utf8))
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("night-2.json"))) as? [String: Any]
        let image = ((saved?["backgrounds"] as? [String: Any])?["accent"] as? [String: Any])?["image"] as? [String: Any]
        let copied = try #require(image?["file"] as? String)
        #expect(copied != "sky.png")
        #expect(try Data(contentsOf: dir.appendingPathComponent(copied)) == Data("picked".utf8))
    }

    @Test func slidersWriteTidyNumbers() throws {
        let data = try JSONSerialization.data(withJSONObject: ["a": ThemeDraft.number(0.85), "b": ThemeDraft.number(12)])
        #expect(String(decoding: data, as: UTF8.self) == #"{"a":0.85,"b":12}"# || String(decoding: data, as: UTF8.self) == #"{"b":12,"a":0.85}"#)
    }

    @Test func demoDataAddsUp() {
        let demo = DemoData.make()
        #expect(abs(demo.usage.byProvider.values.reduce(0, +) - demo.usage.cost) < 0.001)
        #expect(demo.limits.allSatisfy { !$0.windows.isEmpty })
    }

    @Test func nightVariantKeepsBlocksApartFromThePage() throws {
        var light: [ThemeToken: RGBA] = [:]
        for token in ThemeDraft.variantTokens { light[token] = token.standard(dark: false) }
        let dark = ThemePalette.variant(of: light, toDark: true)
        let page = try #require(dark[.base]), blocks = try #require(dark[.neutral]), raised = try #require(dark[.raised])
        #expect(!page.isLight)
        #expect(ThemePalette.contrast(page, blocks) > 1.15)
        #expect(raised.luminance > blocks.luminance)
    }
}
