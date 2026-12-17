import Foundation

/// A complete panel on made-up data: accounts, a group, spend and system readings. Settings live
/// in a throwaway defaults suite and the layout in a temporary folder, so the preview
/// (`--preview --layout-demo`) and tests never read or write the user's accounts, usage or layout.
@MainActor
enum PanelLayoutDemo {
    static let sourceID = "demo"
    static let work = Account.id(sourceID: sourceID, provider: .codex, key: "work")
    static let personal = Account.id(sourceID: sourceID, provider: .codex, key: "personal")

    struct Sandbox {
        let model: AppModel
        let directory: URL
        let suite: String

        /// Removes the temporary layout folder and defaults suite.
        func discard() {
            try? FileManager.default.removeItem(at: directory)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
    }

    static func makeSandbox(now: Date = .now) async -> Sandbox {
        let suite = "Burn.LayoutDemo.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("burn-layout-demo-\(UUID().uuidString)", isDirectory: true)
        let settings = Settings(defaults: defaults)
        var accounts = AccountSettings()
        accounts.preferences[work] = AccountPreferences(label: "Work", color: "sky", icon: "work")
        accounts.preferences[personal] = AccountPreferences(label: "Personal", color: "coral", icon: "home")
        accounts.groups = [AccountGroup(id: "team", name: "Codex team", accountIDs: [work, personal],
                                        presentation: "combined", color: "lavender")]
        settings.setAccountSettings(accounts)

        let store = AccountStore(sources: [
            AccountSource(id: Account.localSourceID(.claude)) {
                [DiscoveredAccount(provider: .claude, key: "default") {
                    limits(.claude, plan: "Max", [("5h", "5h", 38, 2.2), ("week", "Week", 19, 70)], now: now)
                }]
            },
            AccountSource(id: Account.localSourceID(.cursor)) {
                [DiscoveredAccount(provider: .cursor, key: "default") {
                    limits(.cursor, plan: "Pro", [("total", "Month", 45, 290), ("auto", "Auto", 10, 290)], now: now)
                }]
            },
            AccountSource(id: sourceID) {
                [
                    DiscoveredAccount(provider: .codex, key: "work") {
                        limits(.codex, plan: "Pro", [("5h", "5h", 66, 0.8), ("week", "Week", 30, 96)], now: now)
                    },
                    DiscoveredAccount(provider: .codex, key: "personal") {
                        limits(.codex, plan: "Plus", [("5h", "5h", 100, 1.5), ("week", "Week", 72, 30)], now: now)
                    },
                ]
            },
        ])
        let system = SystemMonitor()
        system.pin(systemSnapshot, history: (0..<30).map { 18 + 14 * sin(Double($0) / 3) })
        let model = AppModel(accounts: store, settings: settings, persistence: LayoutPersistence(directory: directory),
                             system: system, fixtureUsage: usage(now: now))
        await store.refresh()
        return Sandbox(model: model, directory: directory, suite: suite)
    }

    nonisolated private static func limits(_ provider: ProviderID, plan: String, _ windows: [(String, String, Double, Double)],
                               now: Date) -> ProviderLimits {
        ProviderLimits(provider: provider, plan: plan,
                       windows: windows.map { LimitWindow(id: $0.0, label: $0.1, percent: $0.2,
                                                          resetsAt: now.addingTimeInterval($0.3 * 3600)) },
                       fetchedAt: now)
    }

    nonisolated static let systemSnapshot = SystemSnapshot(
        disk: .init(total: 994_000_000_000, free: 412_000_000_000),
        memory: .init(used: 21_400_000_000, total: 36_000_000_000, pressure: .normal),
        cpu: 23,
        battery: .init(percent: 84, charging: false, pluggedIn: false, minutes: 410, health: 97, cycles: 112),
        network: .init(down: 1_250_000, up: 180_000),
        apps: [
            .init(id: "1", name: "Xcode", bundlePath: nil, memory: 4_100_000_000, cpu: 12),
            .init(id: "2", name: "Safari", bundlePath: nil, memory: 2_300_000_000, cpu: 4),
            .init(id: "3", name: "Terminal", bundlePath: nil, memory: 900_000_000, cpu: 2),
        ])

    static func usage(now: Date) -> [Period: UsageSummary] {
        let shape: [Double] = [0.3, 0.55, 0.42, 0.8, 0.62, 0.95, 0.5, 0.7, 0.36, 0.88, 0.6, 0.74]
        func summary(_ period: Period, cost: Double, unit: BucketUnit, step: TimeInterval) -> UsageSummary {
            let buckets = shape.enumerated().map { index, part in
                UsageBucket(start: now.addingTimeInterval(-Double(shape.count - index) * step),
                            cost: [.claude: cost / 9 * part, .codex: cost / 18 * part])
            }
            let tokens = Int64(cost * 61_000)
            return UsageSummary(period: period, cost: cost, tokens: tokens,
                                byProvider: [.claude: cost * 0.64, .codex: cost * 0.3, .cursor: cost * 0.06],
                                buckets: buckets, unit: unit,
                                tokensByProvider: [.claude: tokens * 6 / 10, .codex: tokens * 3 / 10, .cursor: tokens / 10],
                                costByModel: ["claude-opus": cost * 0.52, "claude-sonnet": cost * 0.12,
                                              "gpt-5-codex": cost * 0.3, "cursor-auto": cost * 0.06],
                                tokensByModel: ["claude-opus": tokens / 2, "claude-sonnet": tokens / 10,
                                                "gpt-5-codex": tokens * 3 / 10, "cursor-auto": tokens / 10])
        }
        return [
            .today: summary(.today, cost: 18.4, unit: .hour, step: 3600),
            .week: summary(.week, cost: 96.75, unit: .day, step: 86400),
            .month: summary(.month, cost: 312.1, unit: .day, step: 86400 * 2.5),
            .all: summary(.all, cost: 1204.5, unit: .week, step: 86400 * 7),
        ]
    }
}
