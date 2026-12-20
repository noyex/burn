import AppKit
import CoreText
import Foundation
import SwiftUI
import Testing
@testable import Burn

@MainActor
struct LayoutPreviewFixtureTests {
    @Test func previewFixtureIsValid() {
        let doc = LayoutPreviewFixtures.document
        #expect(LayoutEngine.validate(doc).isEmpty)
        #expect(doc.profiles.count == 2)
        let studio = doc.profiles[0].screens.first { $0.id == "screen-studio" }
        #expect(studio?.groups.count == 1)
        #expect(studio?.widgets.count == 7)
    }
}

/// Renders the real editor views offscreen to PNGs, for PR media and visual checks.
///
/// Opt-in and sandboxed: it only runs when `BURN_LAYOUT_SNAPSHOT_DIR` names an output folder and
/// `CFFIXED_USER_HOME` points Burn's support folder at a scratch home, so the loud test theme it
/// writes never lands in the user's themes folder.
///
///     CFFIXED_USER_HOME=$(mktemp -d) BURN_LAYOUT_SNAPSHOT_DIR=/tmp/shots swift test --filter LayoutEditorSnapshots
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["BURN_LAYOUT_SNAPSHOT_DIR"] != nil))
struct LayoutEditorSnapshots {
    private static var output: URL {
        URL(fileURLWithPath: ProcessInfo.processInfo.environment["BURN_LAYOUT_SNAPSHOT_DIR"] ?? NSTemporaryDirectory(),
            isDirectory: true)
    }

    /// True only when Burn's support folder is outside the real home directory.
    private static var sandboxed: Bool {
        guard let entry = getpwuid(getuid()), let home = entry.pointee.pw_dir else { return false }
        let realHome = String(cString: home)
        return !UsageStore.supportDir.hasPrefix(realHome + "/Library")
    }

    private static let loudTheme = """
    {
      "name": "Loud test",
      "colors": {
        "accent": "#FF00FF", "neutral": "#00C800", "neutral-hover": "#00FF00", "text": "#E00000",
        "secondary": "#FF8800", "surface": "#2040FF", "raised": "#00FFFF", "base": "#FFF200",
        "coral": "#8800FF", "mono": "#008877", "lavender": "#FF0088", "sky": "#884400"
      },
      "shape": { "radius": 0, "pill": 0, "gap": 10 },
      "fonts": { "text": "Bricolage Grotesque 12pt", "display": "Bricolage Grotesque 96pt" },
      "backgrounds": {
        "accent": { "pattern": { "type": "dots" } }, "neutral": { "pattern": { "type": "dots" } },
        "surface": { "pattern": { "type": "dots" } }, "coral": { "pattern": { "type": "dots" } },
        "mono": { "pattern": { "type": "dots" } }, "lavender": { "pattern": { "type": "dots" } },
        "sky": { "pattern": { "type": "dots" } }
      }
    }
    """

    /// The built-in look with Burn's own fonts. A test process has no app bundle to load them from,
    /// so they are registered from the repo and named by a theme that changes nothing else.
    private static let brandFontsTheme = """
    { "name": "Built-in look", "fonts": { "text": "Bricolage Grotesque 12pt", "display": "Bricolage Grotesque 96pt" } }
    """

    private static func registerRepoFonts() {
        let fonts = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("assets/Fonts", isDirectory: true)
        let urls = (try? FileManager.default.contentsOfDirectory(at: fonts, includingPropertiesForKeys: nil))?
            .filter { $0.pathExtension == "ttf" } ?? []
        CTFontManagerRegisterFontURLs(urls as CFArray, .process, true, nil)
    }

    private func setTheme(_ name: String) throws {
        try FileManager.default.createDirectory(at: ThemeStore.directory, withIntermediateDirectories: true)
        try Data(Self.loudTheme.utf8).write(to: ThemeStore.directory.appendingPathComponent("loud-test.json"))
        try Data(Self.brandFontsTheme.utf8).write(to: ThemeStore.directory.appendingPathComponent("built-in-look.json"))
        ThemeStore.shared.select(name)
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
    }

    private func render(_ name: String, dark: Bool, width: CGFloat? = nil, _ make: () -> LayoutEditorModel) throws {
        let model = make()
        model.dismissNotice()
        try capture(name, dark: dark, view: LayoutEditorPreviewHost(model: model, width: width))
    }

    private func capture(_ name: String, dark: Bool, view: some View) throws {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: -5000, y: 0, width: 700, height: 900),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        window.orderFrontRegardless()
        for _ in 0..<3 {
            let size = host.fittingSize
            window.setContentSize(size)
            host.frame = NSRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        }
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            Issue.record("no bitmap for \(name)")
            return
        }
        host.cacheDisplay(in: host.bounds, to: rep)
        window.orderOut(nil)
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try FileManager.default.createDirectory(at: Self.output, withIntermediateDirectories: true)
        try data.write(to: Self.output.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
    }

    private func scenarios(prefix: String, dark: Bool) throws {
        try render("\(prefix)view-studio", dark: dark) { LayoutPreviewFixtures.model(screen: "screen-studio") }
        try render("\(prefix)view-usage", dark: dark) { LayoutPreviewFixtures.model(screen: "screen-usage") }
        try render("\(prefix)edit-selected", dark: dark) {
            let m = LayoutPreviewFixtures.model(editing: true, screen: "screen-studio")
            if let id = m.screen.widgets.first(where: { $0.source.targetId == "claude" })?.id { m.select(id) }
            return m
        }
        try render("\(prefix)edit-dragging", dark: dark) {
            let m = LayoutPreviewFixtures.model(editing: true, screen: "screen-studio")
            let metrics = LayoutCanvasMetrics(width: m.panelWidth, gap: Bento.gap)
            if let claude = m.screen.widgets.first(where: { $0.source.targetId == "claude" }) {
                m.beginInteraction(.move, widgetId: claude.id)
                let translation = CGSize(width: metrics.columnStride * 3.2, height: metrics.rowStride * 2.3)
                m.updateInteraction(target: metrics.moving(claude.frame, by: translation), translation: translation)
            }
            return m
        }
        try render("\(prefix)edit-resizing", dark: dark) {
            let m = LayoutPreviewFixtures.model(editing: true, screen: "screen-studio")
            if let spend = m.screen.widgets.first(where: { $0.kind == .spendSummary }) {
                m.select(spend.id)
                m.beginInteraction(.resize, widgetId: spend.id)
                m.updateInteraction(target: LayoutFrame(x: 0, y: 0, w: 8, h: 3), translation: .zero)
            }
            return m
        }
        try render("\(prefix)library", dark: dark) {
            let m = LayoutPreviewFixtures.model(editing: true, screen: "screen-studio")
            m.sheet = .library
            return m
        }
        try render("\(prefix)inspector", dark: dark) {
            let m = LayoutPreviewFixtures.model(editing: true, screen: "screen-studio")
            if let codex = m.screen.widgets.first(where: { $0.source.targetId == "codex" }) { m.select(codex.id) }
            m.sheet = .inspector
            return m
        }
        try render("\(prefix)inspector-wide", dark: dark) {
            let m = LayoutPreviewFixtures.model(editing: true, screen: "screen-studio")
            m.setPanelWidth(LayoutPanelWidth.wide)
            if let note = m.screen.widgets.first(where: { $0.kind == .custom }) { m.select(note.id) }
            m.sheet = .inspector
            return m
        }
        try render("\(prefix)screen-settings", dark: dark) {
            let m = LayoutPreviewFixtures.model(editing: true, screen: "screen-shelf")
            m.sheet = .screen
            return m
        }
        try render("\(prefix)profiles", dark: dark) {
            let m = LayoutPreviewFixtures.model(editing: true, screen: "screen-studio")
            m.sheet = .profiles
            return m
        }
        try render("\(prefix)narrow-view", dark: dark, width: 200) { LayoutPreviewFixtures.model(screen: "screen-studio") }
        try render("\(prefix)empty", dark: dark) {
            let m = LayoutPreviewFixtures.model(editing: true)
            m.addScreen(named: "Evening")
            m.renaming = nil
            return m
        }
    }

    @Test func renderSpendPeriods() async throws {
        try #require(Self.sandboxed)
        Self.registerRepoFonts()
        let sandbox = await PanelLayoutDemo.makeSandbox()
        defer { sandbox.discard(); ThemeStore.shared.select(nil) }
        let app = sandbox.model
        app.loadLayout()
        let layout = try #require(app.layout)
        let widget = try #require(layout.profile.screens.flatMap(\.widgets).first { $0.kind == .spendSummary })
        for name in ["built-in-look", "loud-test"] {
            try setTheme(name)
            for dark in [false, true] {
                let view = VStack(spacing: 8) {
                    ForEach([304, 148, 280, 96], id: \.self) { width in
                        let size = CGSize(width: width, height: width == 280 ? 84 : 112)
                        let context = LayoutWidgetContext(widget: widget, catalog: layout.catalog, size: size,
                                                          columns: width == 304 ? 12 : 6, rows: 2, isEditing: false)
                        PanelLayoutWidget(app: app, context: context).frame(width: size.width, height: size.height)
                    }
                }.padding(8).background(Theme(dark ? .dark : .light).base)
                try capture(name, dark: dark, view: view)
            }
        }
    }

    @Test func renderEditorStates() throws {
        try #require(Self.sandboxed, "Set CFFIXED_USER_HOME to a scratch folder so the test theme stays out of the real one.")
        Self.registerRepoFonts()
        try setTheme("built-in-look")
        try scenarios(prefix: "", dark: false)
        try scenarios(prefix: "", dark: true)
        try setTheme("loud-test")
        try scenarios(prefix: "loud-", dark: false)
        try scenarios(prefix: "loud-", dark: true)
        ThemeStore.shared.select(nil)
    }
}
