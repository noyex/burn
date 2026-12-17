import Foundation
import SwiftUI

/// Made-up accounts and spend for `Burn --preview --demo`, so screenshots of the panel and of
/// Theme Studio show realistic numbers without anyone's real usage.
enum DemoData {
    static func make(now: Date = .now) -> (limits: [ProviderLimits], usage: UsageSummary) {
        let hour: TimeInterval = 3600
        let limits = [
            ProviderLimits(provider: .claude, plan: "Max 5x", windows: [
                LimitWindow(id: "5h", label: "5h", percent: 38, resetsAt: now + 2.4 * hour),
                LimitWindow(id: "week", label: "Week", percent: 61, resetsAt: now + 3 * 24 * hour),
            ], fetchedAt: now),
            ProviderLimits(provider: .codex, plan: "Pro", windows: [
                LimitWindow(id: "5h", label: "5h", percent: 12, resetsAt: now + 4.1 * hour),
                LimitWindow(id: "week", label: "Week", percent: 44, resetsAt: now + 5 * 24 * hour),
            ], fetchedAt: now),
            ProviderLimits(provider: .cursor, plan: "Pro", windows: [
                LimitWindow(id: "month", label: "Month", percent: 83, resetsAt: now + 11 * 24 * hour),
            ], fetchedAt: now),
        ]
        let day: TimeInterval = 24 * hour
        let start = Calendar.current.startOfDay(for: now) - 29 * day
        let buckets = (0..<30).map { i -> UsageBucket in
            // A steady week rhythm with a busier middle, the same on every run.
            let base = 6 + 4 * sin(Double(i) / 2.2) + Double(i % 7 < 5 ? 5 : 1)
            return UsageBucket(start: start + Double(i) * day,
                               cost: [.claude: base * 1.6, .codex: base * 0.7, .cursor: base * 0.25])
        }
        let byProvider = buckets.reduce(into: [ProviderID: Double]()) { sums, bucket in
            for (p, cost) in bucket.cost { sums[p, default: 0] += cost }
        }
        let usage = UsageSummary(period: .all, cost: byProvider.values.reduce(0, +), tokens: 412_800_000,
                                 byProvider: byProvider, buckets: buckets, unit: .day)
        return (limits, usage)
    }

    /// The classic panel on `make()` data, in the same kind of throwaway sandbox as
    /// `PanelLayoutDemo`: its own defaults suite, layout folder and Shelf, nothing of the user's read
    /// or written, nothing fetched or imported.
    @MainActor
    static func makeSandbox(now: Date = .now, proxy: CLIProxyEnvironment? = nil) async -> PanelLayoutDemo.Sandbox {
        let demo = make(now: now)
        let suite = "Burn.Demo.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite), defaults !== UserDefaults.standard else {
            preconditionFailure("Could not create isolated UserDefaults suite '\(suite)'")
        }
        defaults.removePersistentDomain(forName: suite)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("burn-demo-\(UUID().uuidString)", isDirectory: true)
        let shelf = directory.appendingPathComponent("Shelf", isDirectory: true)
        try! FileManager.default.createDirectory(at: shelf, withIntermediateDirectories: true)
        let proxyController = proxy.map { CLIProxyController(environment: $0) }
        let store = AccountStore(sources: (proxyController.map { [$0.accountSource()] } ?? []) + demo.limits.map { limits in
            AccountSource(id: Account.localSourceID(limits.provider)) {
                [DiscoveredAccount(provider: limits.provider, key: "default") { limits }]
            }
        })
        let usage = Dictionary(uniqueKeysWithValues: Period.allCases.map { period in
            (period, UsageSummary(period: period, cost: demo.usage.cost, tokens: demo.usage.tokens,
                                  byProvider: demo.usage.byProvider, buckets: demo.usage.buckets, unit: demo.usage.unit))
        })
        let system = PanelLayoutDemo.makePinnedSystemMonitor()
        let model = AppModel(accounts: store, settings: Settings(defaults: defaults, managesLoginItem: false),
                             proxy: proxyController,
                             persistence: LayoutPersistence(directory: directory),
                             system: system, fixtureUsage: usage, shelfDirectory: shelf, isolated: true)
        model.shelf.start(capturing: false)
        await proxyController?.refresh()
        await store.refresh()
        return PanelLayoutDemo.Sandbox(model: model, directory: directory, suite: suite)
    }
}
