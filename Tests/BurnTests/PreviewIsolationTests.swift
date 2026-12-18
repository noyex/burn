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

    @Test func exportNamingUsesInjectedThemeStoreDirectory() throws {
        let fixture = try PreviewRuntime.makeTempDirectory(prefix: "burn-theme-export-name")
        defer { try? FileManager.default.removeItem(at: fixture) }
        let fm = FileManager.default

        let dirA = fixture.appendingPathComponent("themes-a", isDirectory: true)
        let dirB = fixture.appendingPathComponent("themes-b", isDirectory: true)
        let dirC = fixture.appendingPathComponent("themes-c", isDirectory: true)
        for dir in [dirA, dirB, dirC] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            #expect(dir.standardizedFileURL != ThemeStore.defaultDirectory.standardizedFileURL)
        }

        // Two distinct fake directories both contain the same theme name ("sunset"), with different collision depths.
        try Data(#"{"name":"Sunset"}"#.utf8).write(to: dirA.appendingPathComponent("sunset.json"))
        try Data(#"{"name":"Sunset"}"#.utf8).write(to: dirB.appendingPathComponent("sunset.json"))
        try Data(#"{"name":"Sunset 2"}"#.utf8).write(to: dirB.appendingPathComponent("sunset-2.json"))

        let (suiteA, defaultsA) = try PreviewRuntime.makeIsolatedDefaults(prefix: "Burn.Test.ThemeA")
        let (suiteB, defaultsB) = try PreviewRuntime.makeIsolatedDefaults(prefix: "Burn.Test.ThemeB")
        let (suiteC, defaultsC) = try PreviewRuntime.makeIsolatedDefaults(prefix: "Burn.Test.ThemeC")
        defer {
            for suite in [suiteA, suiteB, suiteC] {
                UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            }
        }

        let storeA = ThemeStore(isolated: true)
        try storeA.configureIsolated(directory: dirA, defaults: defaultsA)
        let storeB = ThemeStore(isolated: true)
        try storeB.configureIsolated(directory: dirB, defaults: defaultsB)
        let storeC = ThemeStore(isolated: true)
        try storeC.configureIsolated(directory: dirC, defaults: defaultsC)

        let draft = ThemeDraft(sourceID: nil, data: nil, directory: nil, fallbackName: "Sunset", name: "Sunset")

        #expect(ThemeStore.freeName(for: "Sunset", in: dirA) == "sunset-2")
        #expect(ThemeStore.freeName(for: "Sunset", in: dirB) == "sunset-3")
        #expect(ThemeStore.freeName(for: "Sunset", in: dirC) == "sunset")
        #expect(storeA.freeName(for: "Sunset") == "sunset-2")
        #expect(storeB.freeName(for: "Sunset") == "sunset-3")
        #expect(storeC.freeName(for: "Sunset") == "sunset")
        #expect(ThemeStudioView.exportName(for: draft, in: storeA) == "sunset-2")
        #expect(ThemeStudioView.exportName(for: draft, in: storeB) == "sunset-3")
        #expect(ThemeStudioView.exportName(for: draft, in: storeC) == "sunset")

        // Computing export names must not create or alter files in any fake directory.
        #expect(try fm.contentsOfDirectory(atPath: dirA.path).sorted() == ["sunset.json"])
        #expect(try fm.contentsOfDirectory(atPath: dirB.path).sorted() == ["sunset-2.json", "sunset.json"])
        #expect(try fm.contentsOfDirectory(atPath: dirC.path).isEmpty)
    }

    @Test nonisolated func previewLaunchLeavesOverHundredSentinelShelfFilesUntouchedInIsolatedHome() async throws {
        let executable = try Self.builtBurnExecutable()
        let fixture = try await PreviewRuntime.makeTempDirectory(prefix: "burn-shelf-sentinel")
        defer { try? FileManager.default.removeItem(at: fixture) }
        let fm = FileManager.default

        let fakeHome = fixture.appendingPathComponent("home", isDirectory: true)
        let supportDir = fakeHome.appendingPathComponent("Library/Application Support/Burn", isDirectory: true)
        let shelfDir = supportDir.appendingPathComponent("Shelf", isDirectory: true)
        let themesDir = supportDir.appendingPathComponent("themes", isDirectory: true)
        let outputDir = fixture.appendingPathComponent("output", isDirectory: true)
        for dir in [shelfDir, themesDir, outputDir] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        // Seed >100 sentinel Shelf PNGs (exceeding ShelfStore.maxItems == 100) plus aged timestamps.
        let sentinelCount = await ShelfStore.maxItems + 5
        let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let oldDate = Date(timeIntervalSince1970: 1_700_000_000)
        for index in 1...sentinelCount {
            let name = String(format: "sentinel-%03d.png", index)
            let url = shelfDir.appendingPathComponent(name)
            try (pngSignature + Data("sentinel-\(index)".utf8)).write(to: url)
            try fm.setAttributes([.modificationDate: oldDate.addingTimeInterval(TimeInterval(index))], ofItemAtPath: url.path)
        }

        try Data(#"{"name":"Sentinel"}"#.utf8).write(to: themesDir.appendingPathComponent("sentinel.json"))
        try Data("sentinel".utf8).write(to: themesDir.appendingPathComponent("active.txt"))
        try Data(#"{"version":1}"#.utf8).write(to: supportDir.appendingPathComponent("layout.json"))
        try Data("sentinel-db".utf8).write(to: supportDir.appendingPathComponent("usage.sqlite"))

        let beforeSnapshot = try Self.snapshotDirectory(supportDir)
        let beforeShelfFiles = try fm.contentsOfDirectory(atPath: shelfDir.path).filter { $0.hasSuffix(".png") }
        #expect(beforeShelfFiles.count == sentinelCount)

        let runs: [(prefix: String, args: [String])] = [
            ("menu", ["--preview", "--demo-bar", "--menu-bar", "--tab", "shelf"]),
            ("layout", ["--preview", "--layout-demo"]),
        ]
        for run in runs {
            let prefix = outputDir.appendingPathComponent(run.prefix).path
            let stderrLog = outputDir.appendingPathComponent("\(run.prefix)-stderr.log")
            let result = try Self.runBurnSubprocess(
                executable: executable,
                arguments: run.args + ["--render-bar", prefix],
                fakeHome: fakeHome,
                stderrLog: stderrLog
            )
            #expect(result.status == 0, "Burn preview failed (status \(result.status)): \(result.stderr)")
            for variant in ["light", "dark"] {
                let pngURL = URL(fileURLWithPath: "\(prefix)-\(variant).png")
                let data = try Data(contentsOf: pngURL)
                #expect(data.starts(with: [0x89, 0x50, 0x4E, 0x47]))
            }
        }

        let afterShelfFiles = try fm.contentsOfDirectory(atPath: shelfDir.path).filter { $0.hasSuffix(".png") }
        #expect(afterShelfFiles.count == sentinelCount)
        let afterSnapshot = try Self.snapshotDirectory(supportDir)
        #expect(afterSnapshot == beforeSnapshot)
    }

    private struct FileSnapshot: Equatable {
        let data: Data
        let modifiedAt: TimeInterval
    }

    nonisolated private static func snapshotDirectory(_ root: URL) throws -> [String: FileSnapshot] {
        let fm = FileManager.default
        let resolvedRoot = root.resolvingSymlinksInPath().path
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: []
        ) else {
            return [:]
        }
        var result: [String: FileSnapshot] = [:]
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey])
            guard values.isRegularFile == true else { continue }
            let path = url.resolvingSymlinksInPath().path
            let relative = String(path.dropFirst(resolvedRoot.count + 1))
            result[relative] = FileSnapshot(
                data: try Data(contentsOf: url),
                modifiedAt: (values.contentModificationDate ?? .distantPast).timeIntervalSince1970
            )
        }
        return result
    }

    nonisolated private static func builtBurnExecutable() throws -> URL {
        let fm = FileManager.default
        if let xctestDir = Bundle.allBundles
            .first(where: { $0.bundlePath.hasSuffix(".xctest") })?
            .bundleURL.deletingLastPathComponent() {
            let candidate = xctestDir.appendingPathComponent("Burn")
            if fm.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let fallback = repoRoot.appendingPathComponent(".build/debug/Burn")
        if fm.isExecutableFile(atPath: fallback.path) { return fallback }
        throw PreviewSandboxError.directoryCreationFailed("Missing built Burn executable at \(fallback.path)")
    }

    nonisolated private static func runBurnSubprocess(
        executable: URL,
        arguments: [String],
        fakeHome: URL,
        stderrLog: URL,
        timeoutSeconds: Double = 20
    ) throws -> (status: Int32, stderr: String) {
        let fm = FileManager.default
        fm.createFile(atPath: stderrLog.path, contents: nil)
        let stderrHandle = try FileHandle(forWritingTo: stderrLog)
        defer { try? stderrHandle.close() }

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments

        var env = ProcessInfo.processInfo.environment
        env["HOME"] = fakeHome.path
        env["CFFIXED_USER_HOME"] = fakeHome.path
        env.removeValue(forKey: "BURN_DB")
        process.environment = env

        process.standardOutput = FileHandle.nullDevice
        process.standardError = stderrHandle

        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        try process.run()

        if done.wait(timeout: .now() + timeoutSeconds) == .timedOut {
            process.terminate()
            _ = done.wait(timeout: .now() + 2)
            let stderrText = (try? String(contentsOf: stderrLog, encoding: .utf8)) ?? ""
            Issue.record("Burn preview subprocess timed out after \(Int(timeoutSeconds))s: \(stderrText)")
            return (-1, stderrText)
        }

        let stderrText = (try? String(contentsOf: stderrLog, encoding: .utf8)) ?? ""
        return (process.terminationStatus, stderrText)
    }
}
