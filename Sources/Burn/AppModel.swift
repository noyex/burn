import Foundation
import Observation

@MainActor
@Observable
final class AppModel {
    nonisolated static let warnPercent: Double = 80

    let accounts: AccountStore
    var connected: [ProviderID] { ProviderID.allCases.filter { accounts.snapshots[Account.localID($0)] != nil } }
    var limits: [ProviderID: LimitState] {
        var limits: [ProviderID: LimitState] = [:]
        for provider in ProviderID.allCases {
            limits[provider] = accounts.snapshots[Account.localID(provider)]?.state
        }
        return limits
    }
    private(set) var usage: UsageSummary?
    private(set) var lastSync: Date?
    private(set) var syncing = false
    /// Percent of the current import, only while one is running.
    private(set) var importPercent: Int?
    /// False until at least one usage record exists (no Claude Code / Codex logs yet).
    private(set) var hasUsage = true
    private(set) var usageError: String?
    /// False while the popover is closed, so its content can animate in on every open.
    var popoverVisible = true
    /// Cards wiggle and can be dragged, hidden or resized. Ends when the panel closes.
    var editingPanel = false

    var period: Period = .all {
        didSet { if period != oldValue { Task { await loadUsage() } } }
    }

    let settings: Settings
    let shelf: ShelfStore
    let updater = Updater()
    let system = SystemMonitor()

    /// Called whenever something shown in the menu bar changes.
    @ObservationIgnored var onMenuBarChange: (() -> Void)?

    @ObservationIgnored private let db = UsageDatabase()
    @ObservationIgnored private var timers: [Timer] = []
    @ObservationIgnored private var checkingUpdates = false
    @ObservationIgnored private var importingUsage = true

    /// `readsLocalAccounts: false` and its own `defaults` give a model that touches neither the real
    /// credentials nor the user's settings, for previews with made-up accounts.
    init(additionalAccountSources: [AccountSource] = [], readsLocalAccounts: Bool = true,
         defaults: UserDefaults = .standard) {
        let fetchers: [any LimitsFetcher] = readsLocalAccounts ? [
            ClaudeLimitsFetcher(), CodexLimitsFetcher(), CursorLimitsFetcher(), AntigravityLimitsFetcher(),
        ] : []
        accounts = AccountStore(sources: fetchers.map(AccountSource.local) + additionalAccountSources)
        settings = Settings(defaults: defaults)
        shelf = ShelfStore(settings: settings)
    }

    func start(capturingClipboard: Bool = true, checkingUpdates: Bool = true, importingUsage: Bool = true) {
        shelf.start(capturing: capturingClipboard)
        system.onAlertChange = { [weak self] in self?.onMenuBarChange?() }
        system.watchAlerts(settings.resourceAlerts)
        self.importingUsage = importingUsage
        Task { await refreshLimits() }
        Task {
            await loadUsage()
            if importingUsage { await sync() }
        }
        schedule(every: 120) { [weak self] in await self?.refreshLimits() }
        if importingUsage {
            schedule(every: 300) { [weak self] in await self?.sync() }
        }
        self.checkingUpdates = checkingUpdates
        if checkingUpdates {
            // Same schedule as the Windows app: a minute in, so the first check doesn't compete
            // with the first import, then every 6 h, retrying a failed check after 30 min.
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(60))
                await self?.checkUpdatesIfDue(every: 6 * 3600, retryAfter: 1800)
            }
            schedule(every: 600) { [weak self] in await self?.checkUpdatesIfDue(every: 6 * 3600, retryAfter: 1800) }
        }
    }

    /// Checks when the last answer is older than `every` and the last attempt older than
    /// `retryAfter`, by the wall clock (a sleeping Mac doesn't count down a timer).
    private func checkUpdatesIfDue(every: TimeInterval, retryAfter: TimeInterval) async {
        guard checkingUpdates,
              (updater.checkedAt.map { Date.now.timeIntervalSince($0) > every }) ?? true,
              (updater.attemptedAt.map { Date.now.timeIntervalSince($0) > retryAfter }) ?? true
        else { return }
        await updater.check()
    }

    func popoverOpened() {
        Task { await refreshLimits(staleAfter: .seconds(30)) }
        if importingUsage, (lastSync.map { Date.now.timeIntervalSince($0) > 60 }) ?? true {
            Task { await sync() }
        }
        // A release shows up the next time the user looks, not hours later.
        Task { await checkUpdatesIfDue(every: 3600, retryAfter: 300) }
    }

    // MARK: Menu bar

    struct MenuBarEntry {
        let provider: ProviderID
        let percent: Double
        let resetsAt: Date?
        var name: String?
        var look = BarLook()
        var stale = false
        var startsGroup = false
    }

    var menuBarEntries: [MenuBarEntry] {
        let bar = settings.barConfig
        if bar.customized {
            return barReadings.map {
                MenuBarEntry(provider: $0.provider, percent: $0.percent, resetsAt: $0.resetsAt,
                             name: $0.name, look: $0.look, stale: $0.stale, startsGroup: $0.startsGroup)
            }
        }
        return connected.compactMap { p in
            guard settings.showsInMenuBar(p), let l = limits[p]?.limits,
                  let w = menuBarWindow(for: l) else { return nil }
            return MenuBarEntry(provider: p, percent: w.percent, resetsAt: w.resetsAt)
        }
    }

    /// The custom bar resolved against the cached accounts; never starts a read.
    var barReadings: [BarReading] {
        BarResolver.resolve(settings.barConfig, snapshots: accounts.snapshots, accounts: settings.accountSettings)
    }

    func menuBarWindow(for limits: ProviderLimits) -> LimitWindow? {
        Self.window(settings.menuBarWindow(limits.provider), in: limits)
    }

    func setBarConfig(_ config: BarConfig) {
        settings.setBarConfig(config)
        onMenuBarChange?()
    }

    /// The window a new entry for `account` starts on: the account's own bar choice, else the provider's.
    func defaultBarWindow(for account: Account) -> String {
        if let window = settings.accountSettings.preferences[account.id]?.barWindow, !window.isEmpty { return window }
        return account.id == Account.localID(account.provider) ? settings.menuBarWindow(account.provider) : BarItem.highest
    }

    /// Turns the custom bar on. The first time it starts from what the bar shows now, so nothing moves.
    func customizeBar(_ on: Bool = true) {
        var bar = settings.barConfig
        guard bar.customized != on else { return }
        if on, bar.items.isEmpty {
            bar.items = connected.filter(settings.showsInMenuBar).map { p in
                BarItem(account: Account.localID(p), provider: p, window: settings.menuBarWindow(p))
            }
        }
        bar.customized = on
        setBarConfig(bar)
    }

    /// Back to one entry per signed-in provider, dropping the custom ones.
    func resetBar() { setBarConfig(BarConfig()) }

    func settingsChanged() { onMenuBarChange?() }

    // MARK: Panel

    /// Window shown big on the provider's card.
    func cardWindow(for limits: ProviderLimits) -> LimitWindow? {
        Self.window(settings.cardWindow(limits.provider), in: limits)
    }

    private static func window(_ choice: String, in limits: ProviderLimits) -> LimitWindow? {
        BarResolver.window(choice, in: limits)
    }

    /// Every provider in the panel's order, hidden and signed out ones included.
    var orderedProviders: [ProviderID] {
        guard settings.panelOrder == .closestToLimit else { return settings.providerOrder }
        return PanelArrangement.closestToLimit(settings.providerOrder) { p in
            limits[p]?.limits.flatMap(cardWindow).map { 100 - $0.percent }
        }
    }

    /// Every connected provider, in order: the Usage tab shows them all.
    var panelProviders: [ProviderID] {
        orderedProviders.filter { connected.contains($0) }
    }

    /// Connected providers the user put on the dashboard, in order.
    var dashboardProviders: [ProviderID] {
        panelProviders.filter { settings.showsOnDashboard($0) }
    }

    /// Shown providers that get a card; the rest get a compact row about signing in or the error.
    var cardProviders: [ProviderID] { panelProviders.filter(hasCard) }

    func hasCard(_ p: ProviderID) -> Bool {
        switch limits[p] ?? .loading {
        case .loading, .loaded: true
        case .failed(_, let last): last != nil
        case .signedOut: false
        }
    }

    /// Size the provider's card has right now, or would have in Custom when it isn't shown.
    func cardSize(_ p: ProviderID) -> CardSize {
        settings.cardSizes(for: cardProviders)[p] ?? settings.customSize(p)
    }

    // MARK: Loading

    private func refreshLimits(staleAfter: Duration = .zero) async {
        await accounts.refresh(staleAfter: staleAfter) { [weak self] in self?.onMenuBarChange?() }
    }

    private func sync() async {
        guard !syncing else { return }
        syncing = true
        do {
            _ = try await UsageImporter.shared.run { [weak self] p in
                guard p.total > 0 else { return }
                let pct = p.done * 100 / p.total
                Task { @MainActor in
                    // Hops can land after sync() finished; ignore them then.
                    if let self, self.syncing, self.importPercent != pct { self.importPercent = pct }
                }
            }
            lastSync = .now
        } catch {
            NSLog("Burn: import failed: \(error)")
        }
        syncing = false
        importPercent = nil
        await loadUsage()
    }

    private func loadUsage() async {
        let period = period
        let db = db
        let (result, any) = await Task.detached {
            (Result { try db.summary(for: period) }, (try? db.hasAnyUsage()) ?? false)
        }.value
        hasUsage = any
        guard period == self.period else { return }
        switch result {
        case .success(let s): usage = s; usageError = nil
        case .failure(let e): usageError = e.localizedDescription
        }
    }

    private func schedule(every seconds: TimeInterval, _ work: @escaping @MainActor () async -> Void) {
        let t = Timer(timeInterval: seconds, repeats: true) { _ in Task { @MainActor in await work() } }
        t.tolerance = seconds * 0.1
        RunLoop.main.add(t, forMode: .common)
        timers.append(t)
    }
}
