import AppKit
import Foundation

/// Parsed startup mode for the Burn macOS app.
enum LaunchMode: Equatable, Sendable {
    case normal
    case preview(PreviewConfiguration)
}

/// Complete, validated configuration for an isolated `--preview` run.
struct PreviewConfiguration: Equatable, Sendable {
    enum Dataset: Equatable, Sendable {
        /// Classic provider preview (`--preview`, `--preview --demo`, `--preview --settings`, etc.).
        case classic
        /// Multi-account synthetic dataset (`--demo-accounts`, `--demo-bar`, `--menu-bar`, `--render-bar`).
        case accounts
        /// Full Burn 2.0 layout workspace with groups and synthetic Shelf (`--layout-demo`).
        case layout
    }

    enum InitialSettingsPage: Equatable, Sendable {
        case root
        case themes
        case proxy
        case menuBar
        case burnFiles
    }

    enum Appearance: Equatable, Sendable {
        case light
        case dark
    }

    var dataset: Dataset = .classic
    var customBar = false
    var proxyDemoState: String?
    var initialSettingsPage: InitialSettingsPage?
    var initialTab: PopoverTab?
    var appearance: Appearance?
    var themeFile: URL?
    var themesDirectory: URL?
    var renderBarPrefix: String?
    var layoutScreen: String?
    var layoutWidth: Double?
    var layoutGroup: String?
    var layoutClassic = false
    var layoutEdit = false
    var openBurnFile: URL?
    /// Offers a made-up Wrapped in the panel and opens it.
    var wrapped = false
    var renderWrappedPrefix: String?
}

enum PreviewLaunchError: Error, Equatable, LocalizedError {
    case requiresPreview([String])
    case missingValue(String)
    case invalidValue(flag: String, value: String)
    case conflictingFlags(String, String)

    var errorDescription: String? {
        switch self {
        case .requiresPreview(let flags):
            "Preview/demo flags require --preview: \(flags.joined(separator: ", "))"
        case .missingValue(let flag):
            "Missing value for \(flag)"
        case .invalidValue(let flag, let value):
            "Invalid value '\(value)' for \(flag)"
        case .conflictingFlags(let first, let second):
            "Cannot combine \(first) and \(second)"
        }
    }
}

enum PreviewSandboxError: Error, LocalizedError {
    case defaultsUnavailable(String)
    case directoryCreationFailed(String)
    case unreadableThemesDirectory(String)
    case unreadableThemeFile(String)
    case barExportFailed(String)
    case imageExportFailed(String)

    var errorDescription: String? {
        switch self {
        case .defaultsUnavailable(let suite):
            "Could not create isolated UserDefaults suite '\(suite)'."
        case .directoryCreationFailed(let path):
            "Could not create isolated preview directory at '\(path)'."
        case .unreadableThemesDirectory(let path):
            "Could not copy preview themes from '\(path)'."
        case .unreadableThemeFile(let path):
            "Could not read explicit theme file at '\(path)'."
        case .barExportFailed(let path):
            "Could not write menu bar snapshot to '\(path)'."
        case .imageExportFailed(let path):
            "Could not write image to '\(path)'."
        }
    }
}

/// Validates and parses preview/demo flags before any app state is initialized.
enum PreviewLaunch {
    private static let previewOnlyFlags: Set<String> = [
        "--demo",
        "--demo-accounts",
        "--demo-bar",
        "--layout-demo",
        "--layout-screen",
        "--layout-width",
        "--layout-group",
        "--layout-classic",
        "--layout-edit",
        "--proxy-demo",
        "--proxy",
        "--menu-bar",
        "--burn-files",
        "--open-burn",
        "--render-bar",
        "--settings",
        "--themes",
        "--theme-file",
        "--themes-directory",
        "--tab",
        "--dark",
        "--light",
        "--wrapped",
        "--render-wrapped",
    ]

    private static func isPreviewOnlyFlag(_ arg: String) -> Bool {
        let name = arg.split(separator: "=", maxSplits: 1).first.map(String.init) ?? arg
        return previewOnlyFlags.contains(name) || name == "--preview" || name.hasPrefix("--demo-")
            || name.hasPrefix("--preview-") || name.hasPrefix("--layout-") || name.hasPrefix("--render-")
    }

    static func parse(arguments: [String]) throws -> LaunchMode {
        let args = Array(arguments.dropFirst())
        let hasPreview = args.contains("--preview")

        if !hasPreview {
            let disallowed = args.filter(isPreviewOnlyFlag)
            if !disallowed.isEmpty {
                throw PreviewLaunchError.requiresPreview(disallowed)
            }
            return .normal
        }
        if let command = args.first(where: { ["--dump", "--import", "--check-theme", "--verify-t3"].contains($0) }) {
            throw PreviewLaunchError.conflictingFlags("--preview", command)
        }

        var config = PreviewConfiguration()
        var hasLayoutDemo = false
        var hasDemoAccounts = false
        var hasDemoBar = false
        var hasMenuBar = false
        var hasBurnFiles = false
        var hasProxy = false
        var hasSettings = false
        var hasThemes = false

        var index = 0
        while index < args.count {
            let arg = args[index]
            func nextValue(for flag: String) throws -> String {
                let nextIndex = index + 1
                guard nextIndex < args.count else { throw PreviewLaunchError.missingValue(flag) }
                let value = args[nextIndex]
                guard !value.isEmpty, !value.hasPrefix("--") else { throw PreviewLaunchError.missingValue(flag) }
                index = nextIndex
                return value
            }

            if arg == "--preview" || arg == "--demo" {
                // Valid preview mode flag.
            } else if arg == "--layout-demo" {
                hasLayoutDemo = true
            } else if arg == "--demo-accounts" {
                hasDemoAccounts = true
            } else if arg == "--demo-bar" {
                hasDemoBar = true
            } else if arg == "--menu-bar" {
                hasMenuBar = true
            } else if arg == "--burn-files" {
                hasBurnFiles = true
            } else if arg == "--open-burn" {
                config.openBurnFile = URL(fileURLWithPath: try nextValue(for: "--open-burn"))
            } else if arg == "--proxy" {
                hasProxy = true
                if config.proxyDemoState == nil { config.proxyDemoState = "connected" }
            } else if arg == "--proxy-demo" {
                config.proxyDemoState = "connected"
            } else if arg.hasPrefix("--proxy-demo=") {
                let state = String(arg.dropFirst("--proxy-demo=".count))
                guard !state.isEmpty else { throw PreviewLaunchError.missingValue("--proxy-demo") }
                config.proxyDemoState = state
            } else if arg == "--settings" {
                hasSettings = true
            } else if arg == "--themes" {
                hasThemes = true
            } else if arg == "--dark" {
                if config.appearance == .light { throw PreviewLaunchError.conflictingFlags("--light", "--dark") }
                config.appearance = .dark
            } else if arg == "--light" {
                if config.appearance == .dark { throw PreviewLaunchError.conflictingFlags("--dark", "--light") }
                config.appearance = .light
            } else if arg == "--render-bar" {
                config.renderBarPrefix = try nextValue(for: "--render-bar")
            } else if arg == "--wrapped" {
                config.wrapped = true
            } else if arg == "--render-wrapped" {
                config.renderWrappedPrefix = try nextValue(for: "--render-wrapped")
            } else if arg == "--theme-file" {
                config.themeFile = URL(fileURLWithPath: try nextValue(for: "--theme-file"))
            } else if arg == "--themes-directory" {
                config.themesDirectory = URL(fileURLWithPath: try nextValue(for: "--themes-directory"), isDirectory: true)
            } else if arg == "--tab" {
                let raw = try nextValue(for: "--tab")
                guard let tab = PopoverTab(rawValue: raw) else {
                    throw PreviewLaunchError.invalidValue(flag: "--tab", value: raw)
                }
                config.initialTab = tab
            } else if arg == "--layout-screen" {
                config.layoutScreen = try nextValue(for: "--layout-screen")
            } else if arg == "--layout-width" {
                let raw = try nextValue(for: "--layout-width")
                guard let width = Double(raw), width.isFinite, width > 0 else {
                    throw PreviewLaunchError.invalidValue(flag: "--layout-width", value: raw)
                }
                config.layoutWidth = width
            } else if arg == "--layout-group" {
                config.layoutGroup = try nextValue(for: "--layout-group")
            } else if arg == "--layout-classic" {
                config.layoutClassic = true
            } else if arg == "--layout-edit" {
                config.layoutEdit = true
            } else if isPreviewOnlyFlag(arg) {
                throw PreviewLaunchError.invalidValue(flag: "--preview", value: arg)
            }
            index += 1
        }

        if hasLayoutDemo {
            config.dataset = .layout
        } else if hasDemoBar || hasDemoAccounts || hasMenuBar || config.renderBarPrefix != nil {
            config.dataset = .accounts
        } else {
            config.dataset = .classic
        }
        config.customBar = hasDemoBar || (config.dataset == .accounts && config.renderBarPrefix != nil)

        if hasThemes {
            config.initialSettingsPage = .themes
        } else if hasProxy {
            config.initialSettingsPage = .proxy
        } else if hasMenuBar {
            config.initialSettingsPage = .menuBar
        } else if hasBurnFiles {
            config.initialSettingsPage = .burnFiles
        } else if hasSettings {
            config.initialSettingsPage = .root
        }

        return .preview(config)
    }
}

/// Manages fail-closed isolated preview runtime state and temporary sandboxes.
@MainActor
enum PreviewRuntime {
    static var isIsolated = false

    struct Sandbox {
        let model: AppModel
        let directory: URL
        let shelfDirectory: URL
        let themesDirectory: URL
        let suites: [String]

        /// Removes the temporary sandbox directory and every throwaway defaults suite.
        func discard() {
            try? FileManager.default.removeItem(at: directory)
            for suite in suites {
                UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            }
        }
    }

    /// Creates a throwaway UserDefaults suite. Never falls back to `.standard`.
    static func makeIsolatedDefaults(prefix: String) throws -> (suite: String, defaults: UserDefaults) {
        let suite = "\(prefix).\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite), defaults !== UserDefaults.standard else {
            throw PreviewSandboxError.defaultsUnavailable(suite)
        }
        defaults.removePersistentDomain(forName: suite)
        return (suite, defaults)
    }

    /// Creates a fresh temporary directory. Never falls back to Burn's real support directory.
    static func makeTempDirectory(prefix: String, base: URL = FileManager.default.temporaryDirectory) throws -> URL {
        let dir = base.appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            throw PreviewSandboxError.directoryCreationFailed(dir.path)
        }
        return dir
    }

    /// Bootstraps a fully isolated preview session: temp directories, throwaway UserDefaults,
    /// synthetic account sources, isolated Shelf and ThemeStore, pinned SystemMonitor, disabled
    /// login items/updater/clipboard/watchers/external actions. Fails closed on any setup error.
    static func bootstrap(
        _ config: PreviewConfiguration,
        themeStore: ThemeStore,
        tempBase: URL = FileManager.default.temporaryDirectory,
        now: Date = .now
    ) async throws -> Sandbox {
        let directory = try makeTempDirectory(prefix: "burn-preview", base: tempBase)
        var suites: [String] = []
        do {
            let shelfDirectory = directory.appendingPathComponent("Shelf", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: shelfDirectory, withIntermediateDirectories: true)
            } catch {
                throw PreviewSandboxError.directoryCreationFailed(shelfDirectory.path)
            }

            let themesDirectory = directory.appendingPathComponent("themes", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: themesDirectory, withIntermediateDirectories: true)
            } catch {
                throw PreviewSandboxError.directoryCreationFailed(themesDirectory.path)
            }
            if let source = config.themesDirectory {
                try copyPreviewThemes(from: source, into: themesDirectory)
            }

            let (settingsSuite, settingsDefaults) = try makeIsolatedDefaults(prefix: "Burn.Preview.Settings")
            suites.append(settingsSuite)
            let (themeSuite, themeDefaults) = try makeIsolatedDefaults(prefix: "Burn.Preview.Theme")
            suites.append(themeSuite)
            let (proxySuite, proxyDefaults) = try makeIsolatedDefaults(prefix: "Burn.Preview.Proxy")
            suites.append(proxySuite)

            do {
                try themeStore.configureIsolated(directory: themesDirectory, defaults: themeDefaults, themeFile: config.themeFile)
            } catch {
                throw PreviewSandboxError.unreadableThemeFile(config.themeFile?.path ?? themesDirectory.path)
            }

            let settings = Settings(defaults: settingsDefaults, managesLoginItem: false, initialTabOverride: config.initialTab)
            let proxyEnv: CLIProxyEnvironment
            if let state = config.proxyDemoState {
                proxyEnv = CLIProxyDemo.environment(state, defaults: proxyDefaults)
            } else {
                proxyEnv = CLIProxyEnvironment.offline(defaults: proxyDefaults)
            }
            let proxyController = CLIProxyController(environment: proxyEnv)

            let sources: [AccountSource]
            let usage: [Period: UsageSummary]
            switch config.dataset {
            case .layout:
                settings.setAccountSettings(PanelLayoutDemo.accountSettings(includingProxyGroup: config.proxyDemoState != nil))
                sources = [proxyController.accountSource()] + PanelLayoutDemo.sources(now: now)
                usage = PanelLayoutDemo.usage(now: now)
                PanelLayoutDemo.writeScreenshots(to: shelfDirectory)
            case .accounts:
                settings.setAccountSettings(DemoAccounts.accountSettings)
                if config.customBar { settings.setBarConfig(DemoAccounts.config) }
                sources = [proxyController.accountSource()] + DemoAccounts.sources
                usage = PanelLayoutDemo.usage(now: now)
                if config.initialTab == .shelf {
                    PanelLayoutDemo.writeScreenshots(to: shelfDirectory)
                }
            case .classic:
                let demo = DemoData.make(now: now)
                sources = [proxyController.accountSource()] + demo.limits.map { limits in
                    AccountSource(id: Account.localSourceID(limits.provider)) {
                        [DiscoveredAccount(provider: limits.provider, key: "default") { limits }]
                    }
                }
                usage = Dictionary(uniqueKeysWithValues: Period.allCases.map { period in
                    (period, UsageSummary(period: period, cost: demo.usage.cost, tokens: demo.usage.tokens,
                                          byProvider: demo.usage.byProvider, buckets: demo.usage.buckets, unit: demo.usage.unit))
                })
                if config.initialTab == .shelf {
                    PanelLayoutDemo.writeScreenshots(to: shelfDirectory)
                }
            }

            let store = AccountStore(sources: sources)
            let system = PanelLayoutDemo.makePinnedSystemMonitor()

            // Finish discovery before AppModel installs the proxy's background refresh callback.
            if config.proxyDemoState != nil {
                await proxyController.refresh()
            }
            await store.refresh()

            let model = AppModel(
                accounts: store,
                settings: settings,
                proxy: proxyController,
                persistence: LayoutPersistence(directory: directory),
                system: system,
                fixtureUsage: usage,
                shelfDirectory: shelfDirectory,
                isolated: true)

            themeStore.onChange = { [weak model] in model?.settingsChanged() }
            model.shelf.start(capturing: false)
            if config.wrapped || config.renderWrappedPrefix != nil { model.wrappedFixture = DemoData.wrapped() }

            if config.dataset == .layout {
                if config.customBar { model.customizeBar() }
                model.loadLayout()
            }
            if let role = config.layoutScreen,
               let layout = model.layout,
               let screen = layout.profile.screens.first(where: { $0.builtInRole?.rawValue == role || $0.id == role }) {
                layout.showScreen(screen.id)
            }
            if let width = config.layoutWidth {
                model.layout?.setPanelWidth(width)
            }
            if let group = config.layoutGroup {
                model.layoutDetail = .group(group)
            }
            if config.layoutClassic { model.useClassicPanel() }
            if config.layoutEdit { model.layout?.beginEditing() }

            return Sandbox(
                model: model,
                directory: directory,
                shelfDirectory: shelfDirectory,
                themesDirectory: themesDirectory,
                suites: suites)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            for suite in suites {
                UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            }
            throw error
        }
    }

    private static func copyPreviewThemes(from source: URL, into directory: URL) throws {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        do {
            for file in try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles) {
                guard file.lastPathComponent == "active.txt" || ["json", "jpg", "jpeg", "png"].contains(file.pathExtension.lowercased()) else { continue }
                let info = try file.resourceValues(forKeys: keys)
                guard info.isRegularFile == true, info.isSymbolicLink != true else { continue }
                try fm.copyItem(at: file, to: directory.appendingPathComponent(file.lastPathComponent))
            }
        } catch {
            throw PreviewSandboxError.unreadableThemesDirectory(source.path)
        }
    }
}
