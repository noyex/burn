import Foundation
import Testing
@testable import Burn

@MainActor
struct PreviewIsolationTests {
    @Test func demoFlagsAndLiveCommandsCannotStartTogether() throws {
        for flag in ["--preview=true", "--demo", "--demo-bar", "--demo-accounts", "--layout-demo",
                     "--proxy", "--proxy-demo=connected", "--menu-bar", "--render-bar", "--themes",
                     "--theme-file=demo.json", "--themes-directory", "--tab", "--dark", "--light"] {
            #expect(throws: PreviewLaunchError.requiresPreview([flag])) {
                try PreviewLaunch.parse(arguments: ["Burn", flag])
            }
        }
        for command in ["--dump", "--import", "--check-theme", "--verify-t3"] {
            #expect(throws: PreviewLaunchError.conflictingFlags("--preview", command)) {
                try PreviewLaunch.parse(arguments: ["Burn", command, "--preview", "--demo-bar"])
            }
        }
        #expect(try PreviewLaunch.parse(arguments: ["Burn", "--dump"]) == .normal)
        #expect(throws: PreviewLaunchError.missingValue("--render-bar")) {
            try PreviewLaunch.parse(arguments: ["Burn", "--preview", "--render-bar", "--dark"])
        }
    }

    @Test func temporaryStoresAndSyntheticBarFollowAccountEdits() async throws {
        let fixture = try PreviewRuntime.makeTempDirectory(prefix: "burn-preview-tests")
        defer { try? FileManager.default.removeItem(at: fixture) }
        let input = fixture.appendingPathComponent("themes", isDirectory: true)
        try FileManager.default.createDirectory(at: input, withIntermediateDirectories: false)
        let active = Data("fixture".utf8)
        let theme = Data(#"{"name":"Fixture"}"#.utf8)
        try active.write(to: input.appendingPathComponent("active.txt"))
        try theme.write(to: input.appendingPathComponent("fixture.json"))

        let mode = try PreviewLaunch.parse(arguments: ["Burn", "--preview", "--demo-bar", "--menu-bar",
                                                        "--tab", "shelf", "--themes-directory", input.path])
        guard case .preview(let config) = mode else { Issue.record("Expected preview mode"); return }
        let store = ThemeStore(isolated: true)
        let sandbox = try await PreviewRuntime.bootstrap(config, themeStore: store, tempBase: fixture)
        defer { sandbox.discard() }
        let model = sandbox.model
        #expect(model.isIsolated)
        #expect(model.settings.isIsolatedDefaults)
        #expect(store.isIsolatedDefaults)
        #expect(store.selected == "fixture")
        let profileTheme = try #require(store.presentation(for: LayoutThemeReference(themeId: "fixture")))
        #expect(profileTheme.directory?.resolvingSymlinksInPath().path == sandbox.themesDirectory.resolvingSymlinksInPath().path)
        #expect(model.shelf.isIsolated)
        #expect(model.shelf.items.count == 4)
        let shelfPath = sandbox.shelfDirectory.resolvingSymlinksInPath().path
        #expect(model.shelf.items.allSatisfy {
            $0.url.deletingLastPathComponent().resolvingSymlinksInPath().path == shelfPath
        })
        #expect(model.usage != nil)
        await model.updater.check()
        #expect(model.updater.attemptedAt == nil)
        store.select(nil)
        #expect(try Data(contentsOf: input.appendingPathComponent("active.txt")) == active)
        #expect(try Data(contentsOf: input.appendingPathComponent("fixture.json")) == theme)

        #expect(model.barReadings.first { $0.itemID == "team" }?.percent == 22)
        #expect(model.barReadings.first { $0.itemID == "side" }?.percent == 86)
        #expect(model.barReadings.first { $0.itemID == "side" }?.stale == true)
        let offline = DemoAccounts.id(.codex, "old")
        #expect(model.accounts.snapshots[offline]?.state.limits == nil)
        #expect(model.accounts.snapshots[offline] != nil)

        var redraws = 0
        model.onMenuBarChange = { redraws += 1 }
        var accounts = model.settings.accountSettings
        accounts.groups[0].name = "Renamed team"
        accounts.groups[0].accountIDs = [DemoAccounts.id(.codex, "team"), offline]
        model.setAccountSettings(accounts)
        #expect(model.settings.accountSettings.groups[0].name == "Renamed team")
        #expect(model.barReadings.first { $0.itemID == "group" }?.percent == 47)
        var bar = model.settings.barConfig
        bar.items[2].window = "week"
        model.setBarConfig(bar)
        #expect(model.barReadings.first { $0.itemID == "team" }?.percent == 47)
        #expect(redraws == 2)
    }

    @Test func invalidSandboxRootAndMissingExplicitThemeFailClosed() async throws {
        let fixture = try PreviewRuntime.makeTempDirectory(prefix: "burn-preview-tests")
        defer { try? FileManager.default.removeItem(at: fixture) }
        let file = fixture.appendingPathComponent("file")
        try Data().write(to: file)
        let store = ThemeStore(isolated: true)
        await #expect(throws: PreviewSandboxError.self) {
            try await PreviewRuntime.bootstrap(PreviewConfiguration(), themeStore: store, tempBase: file)
        }
        var config = PreviewConfiguration()
        config.themeFile = fixture.appendingPathComponent("missing.json")
        await #expect(throws: PreviewSandboxError.self) {
            try await PreviewRuntime.bootstrap(config, themeStore: store, tempBase: fixture)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.path) == ["file"])
    }

    @Test(arguments: ["connected", "notFound"])
    func layoutPreviewKeepsBothProxyAccountsInTheDemoGroup(state: String) async throws {
        var config = PreviewConfiguration()
        config.dataset = .layout
        config.proxyDemoState = state
        config.layoutGroup = "proxy-codex"
        let sandbox = try await PreviewRuntime.bootstrap(config, themeStore: ThemeStore(isolated: true))
        defer { sandbox.discard() }

        let model = sandbox.model
        let linked = state == "connected"
        #expect(model.proxy.phase == (linked ? .connected : .notFound))
        #expect(model.layoutDetail == .group("proxy-codex"))
        let group = try #require(model.settings.accountSettings.groups.first { $0.id == "proxy-codex" })
        #expect(group.accountIDs.count == 2)
        let source = LayoutSourceRef(domain: .accountGroup, targetId: group.id)
        let tile = try #require(model.layoutAccountTile(for: source))
        guard case let .group(_, members) = tile.content else {
            Issue.record("Expected the synthetic proxy group")
            return
        }
        #expect(members.map(\.name) == ["Work Codex", "Side Codex"])
        #expect(members.allSatisfy { ($0.state?.limits != nil) == linked })
        #expect(model.layout?.profile.screens.flatMap(\.widgets).contains { $0.source == source } == true)
    }
}
