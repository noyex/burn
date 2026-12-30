import AppKit
import Foundation
import Observation

@MainActor
@Observable
final class AppModel {
    nonisolated static let warnPercent: Double = 80

    let accounts: AccountStore
    /// The local CLIProxyAPI, if any. Its accounts reach the panel through `accounts`.
    let proxy: CLIProxyController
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
    private(set) var layout: LayoutEditorModel?
    /// A saved or loaded layout exists, so the panel can switch between it and the classic one.
    private(set) var hasSavedLayout = false
    /// An account group opened in full from a layout widget too small to show every account.
    var layoutDetail: AccountTileID?
    /// Coordinates portable `.burn` export, OS double-click intake, preview, and explicit import.
    let burnFiles = BurnFileCoordinator()

    var period: Period = .all {
        didSet {
            guard period != oldValue else { return }
            if let cached = layoutUsage[period] { usage = cached }
            else if !fixtureMode { Task { await loadUsage() } }
        }
    }

    let settings: Settings
    let shelf: ShelfStore
    let updater: Updater
    let system: SystemMonitor
    /// True in previews/demos: blocks background timers, live network/system polling, clipboard and external actions.
    let isIsolated: Bool

    /// Called whenever something shown in the menu bar changes.
    @ObservationIgnored var onMenuBarChange: (() -> Void)?

    @ObservationIgnored private let db: UsageDatabase?
    @ObservationIgnored private var timers: [Timer] = []
    @ObservationIgnored private var sleepObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var displayAsleep = false
    @ObservationIgnored private var checkingUpdates = false
    @ObservationIgnored private var importingUsage = true
    @ObservationIgnored private let layoutPersistence: LayoutPersistence?
    @ObservationIgnored private var layoutUsageTask: Task<Void, Never>?
    /// Calendar hour + timezone identifier of the last loaded usage summary, so unchanged syncs
    /// skip rebuilding summaries unless a day/hour or timezone boundary passed.
    @ObservationIgnored private var usageBucketKey: String?
    private(set) var layoutUsage: [Period: UsageSummary] = [:]
    let fixtureMode: Bool

    convenience init(additionalAccountSources: [AccountSource] = [], proxyEnvironment: CLIProxyEnvironment = .live()) {
        let fetchers: [any LimitsFetcher] = [
            ClaudeLimitsFetcher(), CodexLimitsFetcher(), CursorLimitsFetcher(), AntigravityLimitsFetcher(),
        ]
        let proxy = CLIProxyController(environment: proxyEnvironment)
        let sources = fetchers.map(AccountSource.local) + [proxy.accountSource()] + additionalAccountSources
        self.init(accounts: AccountStore(sources: sources), settings: Settings(), proxy: proxy, persistence: .standard)
    }

    /// `persistence` is where the layout lives; without one (tests) it stays in memory and
    /// never touches the user's `layout.json`. `proxy` defaults to one that never finds a server;
    /// pass one whose `accountSource()` is in `accounts` to show proxy accounts.
    init(accounts: AccountStore, settings: Settings, proxy: CLIProxyController? = nil,
         persistence: LayoutPersistence? = nil,
         system: SystemMonitor = SystemMonitor(), fixtureUsage: [Period: UsageSummary]? = nil,
         shelfDirectory: URL = ShelfStore.directory, isolated: Bool = false) {
        self.accounts = accounts
        self.settings = settings
        let proxy = proxy ?? CLIProxyController(environment: .offline)
        self.proxy = proxy
        self.system = system
        self.isIsolated = isolated
        db = isolated ? nil : UsageDatabase()
        self.updater = Updater(disabled: isolated)
        layoutPersistence = persistence
        fixtureMode = fixtureUsage != nil
        layoutUsage = fixtureUsage ?? [:]
        usage = fixtureUsage?[.all]
        shelf = ShelfStore(settings: settings, directory: shelfDirectory, isolated: isolated)
        shelf.layoutPolicy = { [weak self] in self?.activeShelfSemantics }
        settings.onShelfCaptureChange = { [weak self] in self?.shelf.updateCapturePolling() }
        proxy.onAccountsChanged = { [weak self] in
            Task { await self?.refreshLimits(sourceIDs: [CLIProxyAccounts.sourceID]) }
        }
        extendLayoutCatalog = { [weak self] catalog in
            self?.appendCLIProxyCatalog(to: &catalog)
        }
        // `start()` loads usage once for whichever panel is shown, so this doesn't fetch it too.
        if let persistence, FileManager.default.fileExists(atPath: persistence.documentURL.path) {
            hasSavedLayout = true
            if !settings.classicPanel { loadLayout(loadingUsage: false) }
        }
    }

    /// The live panel stays on its existing layout until the user first opens the editor.
    /// From then on `layout.json` exists and the panel always renders the layout.
    func loadLayout(loadingUsage: Bool = true) {
        guard layout == nil else { return }
        let model = layoutPersistence.map {
            LayoutEditorModel.load(from: $0, catalog: panelWidgetCatalog, legacy: migratedPanelLayout)
        } ?? LayoutEditorModel(document: migratedPanelLayout(), catalog: panelWidgetCatalog)
        model.onEvent = { [weak self] event in self?.handleLayoutEvent(event) }
        layout = model
        hasSavedLayout = true
        if loadingUsage, !fixtureMode { Task { await loadLayoutUsage() } }
    }

    /// The "Edit layout" entry of the classic panel: converts it to a layout once, then edits it.
    func openLayoutEditor() {
        editingPanel = false
        useLayoutPanel()
        layout?.beginEditing()
    }

    /// Back to the classic panel. The layout is saved first and stays on disk, so choosing the
    /// layout again (or "Edit layout…") reopens it as it was. Classic preferences were never changed.
    func useClassicPanel() {
        layoutDetail = nil
        if let layout {
            // Flushes a pending save and leaves editing; no-op on an unchanged layout.
            layout.endEditing()
        }
        layout = nil
        settings.classicPanel = true
        shelf.prune()
        shelf.updateCapturePolling()
    }

    func useLayoutPanel() {
        settings.classicPanel = false
        loadLayout()
        shelf.updateCapturePolling()
    }

    /// Re-reads `layout.json`, e.g. after a `.burn` import replaced it. Edits not yet written are
    /// dropped rather than saved over the new file. Call `layout?.detachFromDisk()` before writing it.
    func reloadLayout() {
        layout?.detachFromDisk()
        layout = nil
        useLayoutPanel()
    }

    /// Reads the saved layout even while the classic panel is active.
    var portableLayoutDocument: LayoutDocument {
        layout?.documentForSaving
            ?? layoutPersistence?.load(legacy: migratedPanelLayout).document
            ?? migratedPanelLayout()
    }

    /// Commits the import synchronously on the main actor, then replaces the old editor before
    /// any queued autosave can run. If saving fails, the current editor stays attached.
    func applyImportedLayout(
        _ document: LayoutDocument,
        preferences: LayoutEditorPreferences? = nil,
        activateProfileId: String? = nil,
        localShelfPolicy: ShelfSemantics? = nil
    ) throws {
        let currentPrefs = preferences ?? layout?.preferences ?? layoutPersistence?.loadPreferences() ?? LayoutEditorPreferences()
        let pruned = currentPrefs.pruned(for: document)
        if let layoutPersistence {
            try layoutPersistence.save(document, preferences: pruned)
            reloadLayout()
        } else {
            settings.classicPanel = false
            let model = LayoutEditorModel(document: document, preferences: pruned, catalog: panelWidgetCatalog)
            model.onEvent = { [weak self] event in self?.handleLayoutEvent(event) }
            layout = model
            hasSavedLayout = true
        }
        let profileId = activateProfileId ?? document.activeProfileId
        if let localShelfPolicy,
           let profile = document.profiles.first(where: { $0.id == profileId }),
           !profile.screens.contains(where: { $0.kind == .shelf }) {
            if settings.shelfRetentionDays > 0 {
                settings.shelfRetentionDays = localShelfPolicy.retentionDays == 0
                    ? 0 : max(settings.shelfRetentionDays, localShelfPolicy.retentionDays)
            }
            settings.shelfCaptureEnabled = localShelfPolicy.captureEnabled
        }
        layout?.showProfile(profileId)
        shelf.updateCapturePolling()
    }

    /// Lets later features (proxy, imports) add sources and library entries to the editor.
    @ObservationIgnored var extendLayoutCatalog: ((inout LayoutWidgetCatalog) -> Void)?

    /// How long screenshots stay. A layout keeps its own value on its Shelf screen; Settings edits that one.
    var shelfRetentionDays: Int {
        get { activeShelfSemantics?.retentionDays ?? settings.shelfRetentionDays }
        set {
            settings.shelfRetentionDays = newValue
            if let layout, let screen = layout.profile.screens.first(where: { $0.kind == .shelf }) {
                layout.updateShelf(on: screen.id) { $0.retentionDays = newValue }
            }
            shelf.prune()
        }
    }

    var activeShelfSemantics: ShelfSemantics? {
        layout?.profile.screens.first(where: { $0.kind == .shelf })?.shelf
    }

    func refreshPanelData() {
        guard !fixtureMode, !isIsolated else { return }
        Task { await refreshLimits() }
        if proxy.phase == .connected || proxy.phase == .idle || proxy.phase == .notFound || proxy.phase == .failed(.notRunning) {
            Task { await proxy.refresh() }
        }
        if importingUsage { Task { await sync() } }
        else { Task { await loadUsage() } }
    }

    func start(capturingClipboard: Bool = true, checkingUpdates: Bool = true, importingUsage: Bool = true) {
        guard !isIsolated else { return }
        shelf.start(capturing: capturingClipboard)
        observeShelfCapture()
        system.onAlertChange = { [weak self] in self?.onMenuBarChange?() }
        system.watchAlerts(settings.resourceAlerts)
        self.importingUsage = importingUsage
        Task { await refreshLimits() }
        // Looks for a local CLIProxyAPI without a key; once connected it refreshes its accounts.
        Task { await proxy.refresh() }
        Task {
            if layout == nil { await loadUsage() } else { await loadLayoutUsage() }
            if importingUsage { await sync() }
        }
        schedule(every: 120) { [weak self] in
            guard let self, !self.displayAsleep else { return }
            await self.refreshLimits()
        }
        if importingUsage {
            // The menu bar only shows limits; opening the panel already syncs if usage is >60s old.
            // Syncing every 30 min in the background keeps logs archived before CLIs prune them at 6x lower cost.
            schedule(every: 1800) { [weak self] in
                guard let self, !self.displayAsleep else { return }
                await self.sync()
            }
        }
        let center = NSWorkspace.shared.notificationCenter
        sleepObservers = [
            center.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.displayAsleep = true
                    self.shelf.setDisplayAsleep(true)
                }
            },
            center.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.displayAsleep = false
                    self.shelf.setDisplayAsleep(false)
                    Task { await self.refreshLimits(staleAfter: .seconds(60)) }
                }
            },
        ]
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
        guard !isIsolated else { return }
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

    /// Saves account labels, visibility and groups, and redraws the menu bar right away.
    func setAccountSettings(_ value: AccountSettings) {
        settings.setAccountSettings(value)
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
    func cardWindow(for limits: ProviderLimits) -> LimitWindow? { cardWindow(for: limits, choice: nil) }

    func cardWindow(for limits: ProviderLimits, choice: String?) -> LimitWindow? {
        Self.window(choice ?? settings.cardWindow(limits.provider), in: limits)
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

    /// Providers still placed and sized by the provider grid in Usage.
    var cardProviders: [ProviderID] { accountTiles(for: .usage).compactMap(\.legacyProvider).filter(hasCard) }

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

    private func refreshLimits(staleAfter: Duration = .zero, sourceIDs: Set<String>? = nil) async {
        await accounts.refresh(staleAfter: staleAfter, sourceIDs: sourceIDs) { [weak self] in self?.onMenuBarChange?() }
    }

    private func sync() async {
        guard !syncing, !fixtureMode, !isIsolated else { return }
        syncing = true
        var changed = true
        let throttle = ProgressThrottle()
        do {
            let outcome = try await UsageImporter.shared.run { [weak self] p in
                guard p.total > 0 else { return }
                let pct = p.done * 100 / p.total
                guard throttle.shouldPublish(pct) else { return }
                Task { @MainActor in
                    // Hops can land after sync() finished; ignore them then.
                    if let self, self.syncing, self.importPercent != pct { self.importPercent = pct }
                }
            }
            changed = outcome.changed
            lastSync = .now
        } catch {
            NSLog("Burn: import failed: \(error)")
        }
        syncing = false
        importPercent = nil
        let currentKey = Self.calendarBucketKey()
        let needsReload = changed || usage == nil || usageError != nil || usageBucketKey != currentKey
            || (layout != nil && layoutUsage.count < Period.allCases.count)
        guard needsReload else { return }
        if layout == nil { await loadUsage() }
        else { await loadLayoutUsage() }
    }

    /// Re-arms observation whenever layout or profile shelf capture settings change so clipboard polling
    /// restarts immediately without waiting for sleep/wake or panel mode switches.
    private func observeShelfCapture() {
        withObservationTracking {
            _ = activeShelfSemantics?.captureEnabled
            _ = settings.shelfCaptureEnabled
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.shelf.updateCapturePolling()
                self.observeShelfCapture()
            }
        }
    }

    private static func calendarBucketKey(now: Date = .now) -> String {
        let cal = Calendar.current
        let comps = cal.dateComponents([.year, .month, .day, .hour], from: now)
        return "\(comps.year ?? 0)-\(comps.month ?? 0)-\(comps.day ?? 0)-\(comps.hour ?? 0)|\(cal.timeZone.identifier)"
    }

    private func loadLayoutUsage() async {
        guard !fixtureMode, let db else { return }
        if let layoutUsageTask {
            await layoutUsageTask.value
            return
        }
        let bucketKey = Self.calendarBucketKey()
        let task = Task {
            let result = await Task.detached {
                Result { try db.summaries(for: Period.allCases, now: .now) }
            }.value
            switch result {
            case .success(let (summaries, hasUsage)):
                self.hasUsage = hasUsage
                layoutUsage = summaries
                usage = summaries[period]
                usageError = nil
                usageBucketKey = bucketKey
            case .failure(let error):
                usageError = error.localizedDescription
            }
        }
        layoutUsageTask = task
        await task.value
        layoutUsageTask = nil
    }

    private func loadUsage() async {
        guard !fixtureMode, let db else { return }
        let period = period
        let bucketKey = Self.calendarBucketKey()
        let result = await Task.detached {
            Result { try db.summaries(for: [period], now: .now) }
        }.value
        guard period == self.period else { return }
        switch result {
        case .success(let (summaries, any)):
            hasUsage = any
            usage = summaries[period]
            usageError = nil
            usageBucketKey = bucketKey
        case .failure(let e):
            usageError = e.localizedDescription
        }
    }

    private func schedule(every seconds: TimeInterval, _ work: @escaping @MainActor () async -> Void) {
        let t = Timer(timeInterval: seconds, repeats: true) { _ in Task { @MainActor in await work() } }
        t.tolerance = seconds * 0.1
        RunLoop.main.add(t, forMode: .common)
        timers.append(t)
    }
}

/// Coalesces import progress callbacks before hopping to the main actor.
private final class ProgressThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var lastPercent = -1
    private var lastSent: ContinuousClock.Instant?

    func shouldPublish(_ percent: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard percent != lastPercent else { return false }
        let now = ContinuousClock.now
        if percent < 100, let last = lastSent, last.duration(to: now) < .milliseconds(200) {
            return false
        }
        lastPercent = percent
        lastSent = now
        return true
    }
}
