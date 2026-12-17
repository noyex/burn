import AppKit

extension MenuBarImage {
    /// The bar drawn for a light or a dark menu bar, for previews inside the app.
    @MainActor
    static func bitmap(entries: [AppModel.MenuBarEntry], dark: Bool, scale: Int = 2) -> NSImage? {
        let image = make(entries: entries, alert: nil)
        let size = NSSize(width: ceil(image.size.width), height: ceil(image.size.height))
        guard size.width > 0, let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        // Set before the context exists, or it draws at one pixel per point.
        rep.size = size
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            image.draw(at: .zero, from: .zero, operation: .sourceOver, fraction: 1)
        }
        NSGraphicsContext.restoreGraphicsState()
        let result = NSImage(size: size)
        result.addRepresentation(rep)
        return result
    }
}

/// Development aid for screenshots: made-up accounts, and the menu bar drawn to PNG files.
/// `--demo-accounts` swaps every real account for the ones below and keeps settings out of the
/// user's defaults; `--demo-bar` also starts from a custom bar. Only with `--preview`.
enum DemoAccounts {
    static var isOn: Bool { CommandLine.arguments.contains("--demo-accounts") || CommandLine.arguments.contains("--demo-bar") }

    @MainActor
    static func makeSandbox(now: Date = .now, proxy: CLIProxyEnvironment? = nil, customBar: Bool = false) async -> PanelLayoutDemo.Sandbox {
        let suite = "Burn.DemoAccounts.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite), defaults !== UserDefaults.standard else {
            preconditionFailure("Could not create isolated UserDefaults suite '\(suite)'")
        }
        defaults.removePersistentDomain(forName: suite)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("burn-demo-accounts-\(UUID().uuidString)", isDirectory: true)
        let shelf = directory.appendingPathComponent("Shelf", isDirectory: true)
        try! FileManager.default.createDirectory(at: shelf, withIntermediateDirectories: true)
        let proxyController = proxy.map { CLIProxyController(environment: $0) }
        let store = AccountStore(sources: (proxyController.map { [$0.accountSource()] } ?? []) + sources)
        let settings = Settings(defaults: defaults, managesLoginItem: false)
        settings.setAccountSettings(accountSettings)
        if customBar { settings.setBarConfig(config) }
        let system = PanelLayoutDemo.makePinnedSystemMonitor()
        let model = AppModel(accounts: store, settings: settings, proxy: proxyController,
                             persistence: LayoutPersistence(directory: directory),
                             system: system, fixtureUsage: PanelLayoutDemo.usage(now: now), shelfDirectory: shelf, isolated: true)
        model.shelf.start(capturing: false)
        await proxyController?.refresh()
        await store.refresh()
        return PanelLayoutDemo.Sandbox(model: model, directory: directory, suite: suite)
    }

    struct DemoError: LocalizedError {
        var errorDescription: String? { "Offline" }
    }

    private static func limits(_ provider: ProviderID, plan: String, age: TimeInterval = 0,
                               _ windows: [(String, String, Double)]) -> ProviderLimits {
        ProviderLimits(provider: provider, plan: plan,
                       windows: windows.map { LimitWindow(id: $0.0, label: $0.1, percent: $0.2,
                                                          resetsAt: Date.now.addingTimeInterval(3 * 3600)) },
                       fetchedAt: Date.now.addingTimeInterval(-age))
    }

    /// Two Codex accounts with different windows, one read two hours ago (stale), and one that is offline.
    private static let accounts: [(ProviderID, String, String, ProviderLimits?)] = [
        (.claude, "work", "Work", limits(.claude, plan: "Max 5x", [("5h", "5h", 38), ("week", "Week", 61)])),
        (.claude, "personal", "Personal", limits(.claude, plan: "Pro", [("5h", "5h", 91), ("week", "Week", 74)])),
        (.codex, "team", "Team", limits(.codex, plan: "Plus", [("5h", "5h", 22), ("week", "Week", 47)])),
        (.codex, "side", "Side", limits(.codex, plan: "Pro", age: 2 * 3600, [("week", "Week", 86)])),
        (.codex, "old", "Old", nil),
        (.cursor, "pro", "Pro", limits(.cursor, plan: "Pro", [("total", "Total", 87)])),
        (.antigravity, "studio", "Studio", limits(.antigravity, plan: "Free", [("5h", "5h", 100), ("week", "Week", 31)])),
    ]

    static func id(_ provider: ProviderID, _ key: String) -> AccountID {
        Account.id(sourceID: "demo.\(provider.rawValue)", provider: provider, key: key)
    }

    static var sources: [AccountSource] {
        ProviderID.allCases.map { provider in
            AccountSource(id: "demo.\(provider.rawValue)") {
                accounts.filter { $0.0 == provider }.map { entry in
                    DiscoveredAccount(provider: provider, key: entry.1, label: entry.2) {
                        guard let limits = entry.3 else { throw DemoError() }
                        return limits
                    }
                }
            }
        }
    }

    /// A group across providers, as the account tiles would save it.
    static var accountSettings: AccountSettings {
        var settings = AccountSettings()
        settings.groups = [AccountGroup(id: "work", name: "Work", accountIDs: [id(.claude, "work"), id(.codex, "team")])]
        settings.preferences[id(.codex, "side")] = AccountPreferences(label: "Side gig")
        return settings
    }

    /// Two Claude accounts, then both Codex accounts (one stale), then the most used in a group,
    /// then a low-only entry that only shows near its limit.
    static var config: BarConfig {
        var config = BarConfig()
        config.customized = true
        var work = BarItem(id: "work", account: id(.claude, "work"), provider: .claude, window: "5h")
        work.look = BarLook(); work.look?.name = true; work.look?.gauge = .ring; work.look?.tone = .coral
        var personal = BarItem(id: "personal", account: id(.claude, "personal"), provider: .claude, window: "5h")
        personal.look = BarLook(); personal.look?.name = true; personal.look?.gauge = .bar; personal.look?.tone = .coral
        var team = BarItem(id: "team", account: id(.codex, "team"), provider: .codex, window: "5h")
        team.startsGroup = true
        team.look = BarLook(); team.look?.name = true; team.look?.gauge = .ring
        var side = BarItem(id: "side", account: id(.codex, "side"), provider: .codex, window: "5h")
        side.look = BarLook(); side.look?.name = true; side.nickname = "Side"
        var group = BarItem(id: "group", group: "work")
        group.startsGroup = true
        group.look = BarLook(); group.look?.gauge = .bar
        var low = BarItem(id: "studio", account: id(.antigravity, "studio"), provider: .antigravity, window: "5h")
        low.startsGroup = true
        low.lowOnly = true
        config.items = [work, personal, team, side, group, low]
        return config
    }
}

/// `--render-bar <prefix>`: draws the menu bar for the current settings in the light and the dark
/// menu bar, to `<prefix>-light.png` and `<prefix>-dark.png`, then quits.
enum BarSnapshot {
    @MainActor
    static func render(model: AppModel, prefix: String) async throws {
        await model.accounts.refresh()
        let entries = model.menuBarEntries
        let pad: CGFloat = 16, scale = 3
        for (name, dark) in [("light", false), ("dark", true)] {
            let outputPath = "\(prefix)-\(name).png"
            guard let image = MenuBarImage.bitmap(entries: entries, dark: dark, scale: scale) else {
                throw PreviewSandboxError.barExportFailed(outputPath)
            }
            let size = NSSize(width: image.size.width + pad * 2, height: 28)
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale,
                                             pixelsHigh: Int(size.height) * scale, bitsPerSample: 8, samplesPerPixel: 4,
                                             hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                             bytesPerRow: 0, bitsPerPixel: 0) else {
                throw PreviewSandboxError.barExportFailed(outputPath)
            }
            rep.size = size
            guard let context = NSGraphicsContext(bitmapImageRep: rep) else {
                throw PreviewSandboxError.barExportFailed(outputPath)
            }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
                Theme.baseNSColor.setFill()
                NSRect(origin: .zero, size: size).fill()
                image.draw(at: NSPoint(x: pad, y: (size.height - image.size.height) / 2), from: .zero,
                           operation: .sourceOver, fraction: 1)
            }
            NSGraphicsContext.restoreGraphicsState()
            guard let png = rep.representation(using: .png, properties: [:]) else {
                throw PreviewSandboxError.barExportFailed(outputPath)
            }
            do {
                try png.write(to: URL(fileURLWithPath: outputPath), options: .atomic)
            } catch {
                throw PreviewSandboxError.barExportFailed(outputPath)
            }
        }
    }
}
