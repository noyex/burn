import AppKit
import Foundation
import Observation

/// What the app needs from the outside world to manage a local CLIProxyAPI. `live` is the real
/// one; tests and previews pass fakes, so nothing reaches a real proxy, Keychain or Homebrew.
struct CLIProxyEnvironment {
    var configHint: @Sendable () -> CLIProxyConfigHint?
    var probe: @Sendable (CLIProxyEndpoint) async -> Bool
    var makeClient: @Sendable (CLIProxyEndpoint) -> CLIProxyClient
    var service: any CLIProxyServiceControl
    var openURL: @MainActor (URL) -> Void
    var openFile: @MainActor (String) -> Void
    var createConfig: @Sendable (String, String) throws -> Void
    var defaults: UserDefaults
    var pollInterval: Duration = .milliseconds(1500)
    /// CLIProxyAPI gives up on a sign-in after five minutes.
    var loginTimeout: Duration = .seconds(300)
    /// Wall clock for the quota cache: when limits were read, observed or refused.
    var now: @Sendable () -> Date = { .now }

    static func live() -> CLIProxyEnvironment {
        let transport = URLSessionCLIProxyTransport(timeout: 2)
        return CLIProxyEnvironment(
            configHint: { CLIProxyConfigHint.read() },
            probe: { (try? await CLIProxyDiscovery.probe($0, transport: transport)) != nil },
            makeClient: { CLIProxyClient(endpoint: $0) },
            service: HomebrewCLIProxyService(),
            openURL: { NSWorkspace.shared.open($0) },
            openFile: { path in
                // Plain text editor: `.conf` has no default app.
                Task { _ = try? await runProcess("/usr/bin/open", ["-t", path], timeout: 10) }
            },
            createConfig: { try CLIProxySetup.createConfig(at: $0, contents: $1) },
            defaults: .standard)
    }
}

/// The connection to one local CLIProxyAPI: discovery, the management key, its accounts and
/// routing, sign-ins and the local service. Reads run in the background; every write starts
/// from a user action in the UI.
@MainActor
@Observable
final class CLIProxyController {
    enum Phase: Equatable {
        case idle
        case searching
        case notFound
        case needsKey
        case checking
        case connected
        case failed(CLIProxyError)
    }

    enum LoginPhase: Equatable {
        case starting
        case waiting
        case failed(String)
        case done
    }

    struct Login: Equatable {
        let provider: CLIProxyProvider
        var phase: LoginPhase
        var state: String?
    }

    private(set) var phase: Phase = .idle
    private(set) var endpoint: CLIProxyEndpoint?
    private(set) var server: CLIProxyServerInfo?
    /// Every credential the proxy lists, including providers Burn does not show.
    private(set) var accounts: [CLIProxyAccount] = []
    private(set) var routing: CLIProxyRouting?
    private(set) var models: [String: Result<[CLIProxyModel], CLIProxyError>] = [:]
    private(set) var login: Login?
    private(set) var install: CLIProxyInstall?
    /// Actions in flight, by `actionID`, so their buttons show progress and can't double-fire.
    private(set) var busy: Set<String> = []
    /// The last failed action, in words the user can act on.
    private(set) var notice: String?
    /// A management key Burn made for the setup page, until it is stored.
    private(set) var proposedKey: String?

    /// Re-reads the proxy's accounts through the shared account cache.
    @ObservationIgnored var onAccountsChanged: (() -> Void)?
    @ObservationIgnored nonisolated let quotaCache: CLIProxyQuotaCache
    @ObservationIgnored private let env: CLIProxyEnvironment
    @ObservationIgnored private var clients: [CLIProxyEndpoint: CLIProxyClient] = [:]
    /// The refresh or typed connect in charge. A newer one takes over; the older one stops
    /// writing state when it resumes.
    @ObservationIgnored private var refreshToken: UUID?
    /// Bumped when the endpoint or key changes. Reads and actions started under an older value
    /// drop their results, so one proxy's answers never land on another.
    @ObservationIgnored private var connection = 0
    /// Where `accounts` came from. While that proxy is down or looked for again, its accounts stay
    /// with their last limits instead of vanishing.
    @ObservationIgnored private var listedEndpoint: CLIProxyEndpoint?
    @ObservationIgnored private var loginTask: Task<Void, Never>?
    @ObservationIgnored private var loginClient: CLIProxyClient?

    static let endpointKey = "cliproxy.endpoint"

    init(environment: CLIProxyEnvironment) {
        env = environment
        quotaCache = CLIProxyQuotaCache(now: environment.now)
        endpoint = environment.defaults.string(forKey: Self.endpointKey).flatMap(CLIProxyEndpoint.init(string:))
    }

    var connected: Bool { phase == .connected }

    /// Short status for the CLIProxyAPI row in Settings.
    var summary: String {
        switch phase {
        case .idle: ""
        case .searching, .checking: "Checking…"
        case .notFound, .failed(.notRunning): "Not running"
        case .needsKey, .failed(.missingKey): "Add key"
        case .failed(.unauthorized), .failed(.invalidKey): "Key rejected"
        case .failed(.locked): "Locked"
        case .failed(.managementKeyNotSet), .failed(.managementUnavailable): "Management off"
        case .failed: "Error"
        case .connected:
            shownAccounts.isEmpty ? "Connected" : "\(shownAccounts.count) \(shownAccounts.count == 1 ? "account" : "accounts")"
        }
    }

    /// Accounts of providers Burn does not show on cards (e.g. Gemini, Kimi).
    var otherAccountCount: Int {
        max(0, accounts.count - shownAccounts.count)
    }

    /// Accounts of the providers Burn shows, in a stable order.
    var shownAccounts: [CLIProxyAccount] {
        accounts.filter { CLIProxyAccounts.provider($0.provider) != nil }
            .sorted { ($0.provider.apiName, CLIProxyAccounts.label($0) ?? $0.name) < ($1.provider.apiName, CLIProxyAccounts.label($1) ?? $1.name) }
    }

    /// The key is rejected or the client is banned: nothing is sent until a new key is stored.
    var needsNewKey: Bool {
        switch phase {
        case .needsKey, .failed(.unauthorized), .failed(.locked), .failed(.invalidKey), .failed(.missingKey): true
        default: false
        }
    }

    private var client: CLIProxyClient? {
        guard let endpoint else { return nil }
        if let existing = clients[endpoint] { return existing }
        // One client per endpoint for the app's lifetime: it holds the rejected-key guard.
        let made = env.makeClient(endpoint)
        clients[endpoint] = made
        return made
    }

    // MARK: - Discovery and key

    private var loginActive: Bool { login?.phase == .starting || login?.phase == .waiting }

    /// Finds the proxy (no key sent), then checks the stored key once.
    func refresh() async {
        guard refreshToken == nil, !loginActive else { return }
        let token = UUID()
        refreshToken = token
        defer { if refreshToken == token { refreshToken = nil } }
        let service = env.service
        let detected = await service.detect()
        guard refreshToken == token else { return }
        install = detected
        if endpoint == nil || phase == .notFound || phase == .failed(.notRunning) || phase == .idle {
            if phase != .connected { phase = .searching }
            let found = await locate()
            guard refreshToken == token else { return }
            guard let found else {
                phase = .notFound
                return
            }
            await use(found)
            guard refreshToken == token else { return }
        }
        await check()
    }

    /// Uses an address the user typed. Only loopback can be expressed. Takes over from a refresh
    /// still waiting on the previous address, and ends a sign-in on another proxy.
    func connect(address: String) async {
        guard let typed = CLIProxyEndpoint(string: address) else {
            notice = "Use an address on this Mac, such as 127.0.0.1:8317"
            return
        }
        let token = UUID()
        refreshToken = token
        defer { if refreshToken == token { refreshToken = nil } }
        notice = nil
        guard await env.probe(typed) else {
            if refreshToken == token { notice = "CLIProxyAPI does not answer at \(typed)" }
            return
        }
        guard refreshToken == token else { return }
        await use(typed)
        guard refreshToken == token else { return }
        await check()
    }

    func storeKey(_ key: String) async {
        guard let client else { return }
        let action = CLIProxyUserAction("Store management key")
        do {
            try await client.storeManagementKey(key, action: action)
            notice = nil
            proposedKey = nil
            await startConnection()
            await check()
        } catch {
            notice = error.localizedDescription
        }
    }

    func forgetKey() async {
        guard let client else { return }
        do {
            try await client.removeManagementKey(action: CLIProxyUserAction("Forget management key"))
        } catch {
            notice = error.localizedDescription
            return
        }
        endLogin()
        server = nil
        routing = nil
        accounts = []
        listedEndpoint = nil
        models = [:]
        phase = .needsKey
        await startConnection()
        onAccountsChanged?()
    }

    /// Drops every read, cached limit and queued result of the previous endpoint or key.
    private func startConnection() async {
        connection += 1
        await quotaCache.reset(connection: connection)
    }

    private func locate() async -> CLIProxyEndpoint? {
        if let saved = endpoint, await env.probe(saved) { return saved }
        let hint = env.configHint
        let read = await Task.detached { hint() }.value
        if read?.tlsEnabled == true { return nil }
        for candidate in CLIProxyDiscovery.candidates(hint: read) where await env.probe(candidate) {
            return candidate
        }
        return nil
    }

    private func use(_ found: CLIProxyEndpoint) async {
        env.defaults.set(found.description, forKey: Self.endpointKey)
        guard found != endpoint else { return }
        endLogin()
        endpoint = found
        phase = .checking
        server = nil
        routing = nil
        accounts = []
        listedEndpoint = nil
        models = [:]
        await startConnection()
    }

    private func check() async {
        guard let client else { return }
        let generation = connection
        let hasKey = await client.hasManagementKey()
        guard generation == connection else { return }
        guard hasKey else {
            phase = .needsKey
            onAccountsChanged?()
            return
        }
        if phase != .connected { phase = .checking }
        let result: Result<CLIProxyServerInfo, CLIProxyError>
        do {
            result = .success(try await client.serverInfo())
        } catch let error as CLIProxyError {
            result = .failure(error)
        } catch {
            result = .failure(.badResponse)
        }
        guard generation == connection else { return }
        switch result {
        case .success(let info):
            server = info
            phase = .connected
            onAccountsChanged?()
            await loadRouting()
        case .failure(let error):
            phase = .failed(error)
            onAccountsChanged?()
        }
    }

    // MARK: - Background reads

    struct Listing {
        let client: CLIProxyClient
        let accounts: [CLIProxyAccount]
        let connection: Int
    }

    /// For the account cache: the proxy's accounts, or nil when there are none to show (no proxy
    /// set up, the key forgotten, another proxy chosen). Throws when they can't be read right
    /// now, which keeps the last limits with the reason.
    func backgroundAccounts() async throws -> Listing? {
        // A switch while this read waits restarts it on the new connection, so its accounts
        // arrive even though the shared cache skips a source that is already refreshing.
        for _ in 0..<3 {
            let generation = connection
            switch phase {
            case .connected:
                break
            case .needsKey:
                return nil
            case .idle, .searching, .checking, .notFound:
                // The proxy answered before and is down or being looked for again: its accounts
                // stay, marked stale, until it answers, another proxy replaces it or the key goes.
                guard let listed = listedEndpoint, listed == endpoint else { return nil }
                guard phase == .notFound else { throw CLIProxyError.notRunning }
                try await recheck(listed)
            case .failed(.locked(let message)):
                // An IP ban runs out by itself. Nothing is sent before that.
                guard let client, await !client.isLocked() else { throw CLIProxyError.locked(message) }
                guard generation == connection else { continue }
                guard let endpoint else { return nil }
                try await recheck(endpoint)
            case .failed(let error) where Self.isTransient(error):
                // The proxy may be back (restarted, Mac woke up).
                guard let endpoint else { return nil }
                try await recheck(endpoint)
            case .failed(let error):
                // Rejected key or management off: no request until the user acts.
                throw error
            }
            guard generation == connection else { continue }
            guard let client else { return nil }
            let list: [CLIProxyAccount]
            do {
                list = try await client.accounts()
            } catch let error as CLIProxyError {
                guard generation == connection else { continue }
                phase = .failed(error)
                throw error
            }
            guard generation == connection else { continue }
            accounts = list
            listedEndpoint = endpoint
            let keys = Set(list.map(CLIProxyAccounts.key))
            models = models.filter { keys.contains($0.key) }
            await quotaCache.keep(keys)
            guard generation == connection else { continue }
            return Listing(client: client, accounts: list, connection: generation)
        }
        throw CancellationError()
    }

    /// Probes without a key first: a refused or foreign port never gets the key.
    private func recheck(_ endpoint: CLIProxyEndpoint) async throws {
        let generation = connection
        guard await env.probe(endpoint) else {
            if generation == connection, phase != .notFound { phase = .failed(.notRunning) }
            throw CLIProxyError.notRunning
        }
        guard generation == connection else { return }
        await check()
        guard generation == connection else { return }
        if case .failed(let error) = phase { throw error }
        guard phase == .connected else { throw CLIProxyError.notRunning }
    }

    static func isTransient(_ error: CLIProxyError) -> Bool {
        switch error {
        case .notRunning, .timedOut, .transport, .badResponse, .http: true
        default: false
        }
    }

    /// One account source for the shared cache; `AppModel` registers it at launch.
    nonisolated func accountSource() -> AccountSource {
        let cache = quotaCache
        return AccountSource(id: CLIProxyAccounts.sourceID) { [weak self] in
            guard let self, let listing = try await self.backgroundAccounts() else { return [] }
            let client = listing.client
            return CLIProxyAccounts.discovered(listing.accounts) { account in
                try await cache.quota(for: account, connection: listing.connection) { try await client.quota(for: $0) }
            }
        }
    }

    func loadRouting() async {
        guard let client else { return }
        let generation = connection
        let read = try? await client.routing()
        guard generation == connection else { return }
        routing = read
    }

    func loadModels(for account: CLIProxyAccount) async {
        guard let client, models[account.id] == nil, isListed(account) else { return }
        let generation = connection
        let result: Result<[CLIProxyModel], CLIProxyError>
        do {
            result = .success(try await client.models(for: account))
        } catch let error as CLIProxyError {
            result = .failure(error)
        } catch {
            result = .failure(.badResponse)
        }
        guard generation == connection else { return }
        models[account.id] = result
    }

    // MARK: - Sign-in

    /// Runs until the sign-in completes, fails, times out, is cancelled or the connection changes.
    /// It does not depend on Settings staying open: the browser often covers or hides it.
    func startLogin(_ provider: CLIProxyProvider, recovering account: CLIProxyAccount? = nil) {
        guard let client, !loginActive else { return }
        let action = CLIProxyUserAction("Sign in to \(provider.apiName)")
        login = Login(provider: provider, phase: .starting)
        loginClient = client
        notice = nil
        let env = env
        let cache = quotaCache
        loginTask = Task { [weak self] in
            do {
                let session = try await client.startLogin(provider, recovering: account, action: action)
                guard let self, !Task.isCancelled else {
                    try? await client.cancelLogin(state: session.state, action: CLIProxyUserAction("Cancel sign-in"))
                    return
                }
                self.login?.state = session.state
                self.login?.phase = .waiting
                env.openURL(session.url)
                let deadline = ContinuousClock.now + env.loginTimeout
                while ContinuousClock.now < deadline {
                    try await Task.sleep(for: env.pollInterval)
                    let status = try await client.loginStatus(state: session.state)
                    try Task.checkCancellation()
                    switch status {
                    case .waiting:
                        continue
                    case .completed:
                        self.login?.phase = .done
                        self.loginClient = nil
                        // The account may have been rejected before; read it again now.
                        await cache.forgetFailures()
                        self.onAccountsChanged?()
                        return
                    case .failed(let message):
                        self.login?.phase = .failed(message)
                        self.loginClient = nil
                        return
                    }
                }
                try? await client.cancelLogin(state: session.state, action: CLIProxyUserAction("Cancel sign-in"))
                self.login?.phase = .failed("Sign-in timed out. Try again.")
                self.loginClient = nil
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.login?.phase = .failed(error.localizedDescription)
                self.loginClient = nil
            }
        }
    }

    /// Stops waiting and tells the proxy to drop the session.
    func cancelLogin() {
        endLogin()
    }

    /// Cancels a running sign-in on the proxy that started it, which may no longer be the
    /// current one.
    private func endLogin() {
        let active = loginActive
        loginTask?.cancel()
        loginTask = nil
        let state = login?.state
        let client = loginClient
        loginClient = nil
        login = nil
        guard active, let client, let state else { return }
        let action = CLIProxyUserAction("Cancel sign-in")
        Task { try? await client.cancelLogin(state: state, action: action) }
    }

    func dismissLogin() {
        if login?.phase == .starting || login?.phase == .waiting { return }
        login = nil
    }

    // MARK: - Account actions

    static func actionID(_ name: String, _ account: CLIProxyAccount? = nil) -> String {
        account.map { "\(name):\($0.id)" } ?? name
    }

    func setDisabled(_ disabled: Bool, _ account: CLIProxyAccount) async {
        await perform(Self.actionID("disable", account), "Turn account \(disabled ? "off" : "on")", account: account) { client, action in
            try await client.setDisabled(disabled, account: account, action: action)
        }
    }

    func disconnect(_ account: CLIProxyAccount) async {
        await perform(Self.actionID("delete", account), "Disconnect account", account: account) { client, action in
            try await client.delete(account, action: action)
        }
    }

    func resetCooldown(_ account: CLIProxyAccount) async {
        await perform(Self.actionID("cooldown", account), "Reset cooldown", account: account) { client, action in
            try await client.resetCooldown(account, action: action)
        }
    }

    func releaseSessions(_ account: CLIProxyAccount) async {
        await perform(Self.actionID("affinity", account), "Release sessions", account: account) { client, action in
            _ = try await client.releaseAffinity(of: account, action: action)
        }
    }

    func setPriority(_ priority: Int?, weight: Int?, _ account: CLIProxyAccount) async {
        await perform(Self.actionID("fields", account), "Change priority", account: account) { client, action in
            try await client.setRouting(priority: priority, weight: weight, account: account, action: action)
        }
    }

    // MARK: - Routing (config writes)

    func setStrategy(_ strategy: CLIProxyRoutingStrategy) async {
        await writeRouting("strategy") { client, etag, action in
            try await client.setStrategy(strategy, etag: etag, action: action)
        }
    }

    func setSessionAffinity(_ on: Bool) async {
        await writeRouting("affinity") { client, etag, action in
            try await client.setSessionAffinity(on, etag: etag, action: action)
        }
    }

    func setSessionAffinityTTL(_ ttl: String) async {
        await writeRouting("ttl") { client, etag, action in
            try await client.setSessionAffinityTTL(ttl, etag: etag, action: action)
        }
    }

    /// Writes with the ETag last read. If the file changed meanwhile, nothing is overwritten:
    /// the new values are read back and the user decides again.
    private func writeRouting(_ id: String,
                              _ write: @escaping (CLIProxyClient, String?, CLIProxyUserAction) async throws -> String?) async {
        let etag = routing?.etag
        await perform("routing.\(id)", "Change routing", refreshAccounts: false) { client, action in
            _ = try await write(client, etag, action)
        }
        await loadRouting()
    }

    /// The account is in the current connection's list (its fields may have changed since).
    private func isListed(_ account: CLIProxyAccount) -> Bool {
        accounts.contains { $0.id == account.id && $0.name == account.name && $0.provider == account.provider }
    }

    /// Runs a user action on the current connection. An account must come from that
    /// connection's list; a result that arrives after a switch is dropped.
    private func perform(_ id: String, _ reason: String, account: CLIProxyAccount? = nil,
                         refreshAccounts: Bool = true,
                         _ body: (CLIProxyClient, CLIProxyUserAction) async throws -> Void) async {
        guard let client, !busy.contains(id) else { return }
        if let account, !isListed(account) {
            notice = "This account is no longer available"
            return
        }
        let action = CLIProxyUserAction(reason)
        let generation = connection
        busy.insert(id)
        defer { busy.remove(id) }
        notice = nil
        var failure: Error?
        do {
            try await body(client, action)
        } catch {
            failure = error
        }
        guard generation == connection else { return }
        switch failure {
        case nil:
            break
        case CLIProxyError.conflict?:
            notice = "CLIProxyAPI settings changed meanwhile. Check them and try again."
        case let error as CLIProxyError:
            notice = error.localizedDescription
            if case .unauthorized = error { phase = .failed(error) }
            if case .locked = error { phase = .failed(error) }
        case let error?:
            notice = error.localizedDescription
        }
        if refreshAccounts { onAccountsChanged?() }
    }

    // MARK: - Local service and setup

    var canManageService: Bool { install?.kind == .homebrew }

    func runService(_ command: CLIProxyServiceCommand) async {
        guard let install, !busy.contains("service") else { return }
        busy.insert("service")
        defer { busy.remove("service") }
        notice = nil
        do {
            try await env.service.run(command, on: install)
        } catch {
            notice = error.localizedDescription
        }
        self.install = await env.service.detect()
        if command == .stop {
            phase = .failed(.notRunning)
            onAccountsChanged?()
            return
        }
        // The service takes a moment to listen; discovery probes without a key.
        try? await Task.sleep(for: .seconds(1))
        phase = .idle
        await refresh()
    }

    /// A fresh key for the setup page; shown once, stored only when the user says so.
    func proposeKey() {
        if proposedKey == nil { proposedKey = CLIProxySetup.generateKey() }
    }

    /// Creates the Homebrew config with the proposed key, only when none exists, and stores
    /// the key for the endpoint it configures.
    func createConfig() async {
        guard let path = install?.configPath, install?.configExists == false, let key = proposedKey else { return }
        let port = endpoint?.port ?? CLIProxyEndpoint.defaultPort
        do {
            try env.createConfig(path, CLIProxySetup.configTemplate(port: port, managementKey: key,
                                                                   apiKey: CLIProxySetup.generateKey()))
        } catch {
            notice = error.localizedDescription
            install = await env.service.detect()
            return
        }
        if endpoint == nil, let standard = CLIProxyEndpoint(port: port) { await use(standard) }
        install = await env.service.detect()
        await storeKey(key)
    }

    func openConfig() {
        guard let path = install?.configPath, install?.configExists == true else { return }
        env.openFile(path)
    }

    func open(_ url: URL) { env.openURL(url) }

    func clearNotice() { notice = nil }
}
