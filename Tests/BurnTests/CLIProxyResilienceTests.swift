import Foundation
import Testing
@testable import Burn

/// Outages, rejected accounts, proxy switches and sign-ins against a scripted proxy. Synthetic
/// data only: no network, Keychain, Homebrew or user files.
@MainActor
struct CLIProxyResilienceTests {
    let fake = FakeCLIProxyTransport()
    let clock = TestClock()
    let reachable = Reachable([.standard])
    let state = ProxyState()
    static let second = CLIProxyEndpoint(port: 9001)!

    final class Reachable: @unchecked Sendable {
        private let lock = NSLock()
        private var endpoints: Set<CLIProxyEndpoint>
        init(_ endpoints: Set<CLIProxyEndpoint>) { self.endpoints = endpoints }
        func contains(_ endpoint: CLIProxyEndpoint) -> Bool { lock.withLock { endpoints.contains(endpoint) } }
        func set(_ endpoint: CLIProxyEndpoint, _ up: Bool) {
            _ = lock.withLock { up ? endpoints.insert(endpoint).inserted : endpoints.remove(endpoint) != nil }
        }
    }

    /// What each scripted proxy answers. Keyed by port, then by `auth_index`.
    final class ProxyState: @unchecked Sendable {
        private let lock = NSLock()
        var files: [Int: [[String: Any]]] = [:]
        /// Upstream answer per account: (status_code, body).
        var usage: [String: (Int, String)] = [:]
        /// The Codex workspace each account must be read with.
        var workspace: [String: String] = [:]
        var deleteStatus: [Int: Int] = [:]

        func with<T>(_ body: (ProxyState) -> T) -> T { lock.withLock { body(self) } }
    }

    final class Opened: @unchecked Sendable { var urls: [URL] = [] }

    // MARK: Fixtures

    static func codex(_ index: String, email: String, workspace: String, observedAt: Date? = nil,
                      fivePercent: Int = 99) -> [String: Any] {
        var file: [String: Any] = [
            "id": "codex-\(email)-team.json", "auth_index": index, "name": "codex-\(email)-team.json",
            "provider": "codex", "label": email, "email": email, "status": "active", "disabled": false,
            "id_token": ["chatgpt_account_id": workspace, "plan_type": "team"],
        ]
        if let observedAt {
            file["quota"] = [
                "observed_at": ISO8601DateFormatter().string(from: observedAt),
                "signals": [
                    "X-Codex-Primary-Used-Percent": "\(fivePercent)",
                    "X-Codex-Primary-Window-Minutes": "300",
                    "X-Codex-Secondary-Used-Percent": "\(fivePercent)",
                    "X-Codex-Secondary-Window-Minutes": "10080",
                ],
            ]
        }
        return file
    }

    static func usage(five: Int, fiveReset: Int, week: Int, weekReset: Int) -> (Int, String) {
        (200, #"{"plan_type":"team","rate_limit":{"primary_window":{"used_percent":\#(five),"limit_window_seconds":18000,"reset_at":\#(fiveReset)},"secondary_window":{"used_percent":\#(week),"limit_window_seconds":604800,"reset_at":\#(weekReset)}}}"#)
    }

    func serve() {
        let state = state
        fake.handle { request in
            let port = request.url.port ?? 0
            switch (request.method, request.url.path) {
            case ("GET", "/v8/management/server/server-id"):
                return .init(headers: ["X-CPA-VERSION": "8.1.28"], body: ["server-id": "srv-\(port)"])
            case ("GET", "/v8/management/config/routing"):
                return .init(headers: ["ETag": "\"r\(port)\""], body: ["strategy": "round-robin"])
            case ("GET", "/v8/management/credentials"):
                return .init(body: ["files": state.with { $0.files[port] ?? [] }])
            case ("DELETE", "/v8/management/credentials"):
                let status = state.with { $0.deleteStatus[port] ?? 200 }
                return .init(status: status, body: status == 200 ? ["status": "ok"] : ["error": "invalid management key"])
            case ("POST", "/v8/management/requests/api-call"):
                let json = FakeCLIProxyTransport.json(request) ?? [:]
                let index = json["auth_index"] as? String ?? ""
                let sentWorkspace = (json["header"] as? [String: String])?["ChatGPT-Account-Id"]
                return state.with { state in
                    // A read sent with another account's workspace would mix their limits.
                    guard sentWorkspace == state.workspace[index], let (status, body) = state.usage[index] else {
                        return .init(body: ["status_code": 500, "body": "{}"])
                    }
                    return .init(body: ["status_code": status, "body": body])
                }
            case ("POST", "/v8/management/oauth/auth-url"):
                return .init(body: ["url": "https://auth.openai.com/oauth/authorize?x=1", "state": "st-\(port)"])
            case ("GET", "/v8/management/oauth/status"):
                return .init(body: ["status": "wait"])
            case ("DELETE", "/v8/management/oauth/session"):
                return .init(body: ["status": "ok"])
            default:
                return nil
            }
        }
    }

    /// Two Codex accounts on the default port, in different workspaces, with independent windows.
    func serveTwoCodexAccounts() {
        let now = Int(clock.now.timeIntervalSince1970)
        state.with { state in
            state.files[8317] = [
                Self.codex("c0dea1", email: "alpha@example.com", workspace: "ws-alpha"),
                Self.codex("c0deb2", email: "beta@example.com", workspace: "ws-beta"),
            ]
            state.workspace = ["c0dea1": "ws-alpha", "c0deb2": "ws-beta"]
            state.usage = [
                "c0dea1": Self.usage(five: 20, fiveReset: now + 3600, week: 40, weekReset: now + 3 * 86400),
                "c0deb2": Self.usage(five: 70, fiveReset: now + 7200, week: 10, weekReset: now + 6 * 86400),
            ]
        }
        serve()
    }

    func environment(secrets: FakeCLIProxySecrets, opened: Opened = Opened(),
                     loginTimeout: Duration = .seconds(2)) -> CLIProxyEnvironment {
        let transport = fake
        let reachable = reachable
        let clock = clock
        return CLIProxyEnvironment(
            configHint: { nil },
            probe: { reachable.contains($0) && !transport.down },
            makeClient: { CLIProxyClient(endpoint: $0, transport: transport, secrets: secrets, date: { clock.now }) },
            service: CLIProxyIntegrationTests.FakeService(),
            openURL: { opened.urls.append($0) },
            openFile: { _ in },
            createConfig: { _, _ in },
            defaults: UserDefaults(suiteName: "burn.tests.cliproxy.\(UUID().uuidString)")!,
            pollInterval: .milliseconds(5),
            loginTimeout: loginTimeout,
            now: { clock.now })
    }

    func connected(_ secrets: FakeCLIProxySecrets = FakeCLIProxySecrets("k")) async -> (CLIProxyController, AccountStore) {
        let controller = CLIProxyController(environment: environment(secrets: secrets))
        await controller.refresh()
        #expect(controller.phase == .connected)
        return (controller, AccountStore(sources: [controller.accountSource()]))
    }

    func snapshot(_ store: AccountStore, _ label: String) -> AccountSnapshot? {
        store.snapshots.values.first { $0.account.label == label }
    }

    func windows(_ snapshot: AccountSnapshot?) -> [String: Double] {
        Dictionary(uniqueKeysWithValues: (snapshot?.state.limits?.windows ?? []).map { ($0.id, $0.percent) })
    }

    func apiCalls(_ index: String) -> Int {
        fake.requests.filter {
            $0.url.path == "/v8/management/requests/api-call" && FakeCLIProxyTransport.json($0)?["auth_index"] as? String == index
        }.count
    }

    func isLoaded(_ snapshot: AccountSnapshot?) -> Bool {
        if case .loaded = snapshot?.state { true } else { false }
    }

    func isStale(_ snapshot: AccountSnapshot?) -> Bool {
        if case .failed(_, let last?) = snapshot?.state { !last.windows.isEmpty } else { false }
    }

    func isSignedOut(_ snapshot: AccountSnapshot?) -> Bool {
        if case .signedOut = snapshot?.state { true } else { false }
    }

    // MARK: Two Codex accounts, one loses authorization

    @Test func twoCodexWorkspacesKeepIndependentWindowsWhenOneLosesAuthorization() async throws {
        serveTwoCodexAccounts()
        let (controller, store) = await connected()
        defer { withExtendedLifetime(controller) {} }
        await store.refresh()

        let now = clock.now
        let alpha = snapshot(store, "alpha@example.com")
        let beta = snapshot(store, "beta@example.com")
        #expect(windows(alpha) == ["5h": 20, "week": 40])
        #expect(windows(beta) == ["5h": 70, "week": 10])
        #expect(alpha?.state.limits?.windows.map(\.resetsAt) == [now.addingTimeInterval(3600), now.addingTimeInterval(3 * 86400)])
        #expect(beta?.state.limits?.windows.map(\.resetsAt) == [now.addingTimeInterval(7200), now.addingTimeInterval(6 * 86400)])
        #expect(apiCalls("c0dea1") == 1 && apiCalls("c0deb2") == 1)

        // Alpha loses authorization. The proxy still lists a recent observation made before that.
        state.with { state in
            state.usage["c0dea1"] = (401, #"{"error":"token revoked"}"#)
            state.files[8317]?[0] = Self.codex("c0dea1", email: "alpha@example.com", workspace: "ws-alpha",
                                               observedAt: clock.now.addingTimeInterval(500), fivePercent: 5)
        }
        clock.advance(601)
        await store.refresh()
        #expect(isSignedOut(snapshot(store, "alpha@example.com")))
        #expect(snapshot(store, "alpha@example.com")?.state.limits == nil)
        #expect(windows(snapshot(store, "beta@example.com")) == ["5h": 70, "week": 10])
        #expect(apiCalls("c0dea1") == 2 && apiCalls("c0deb2") == 2)

        // No retry storm: the rejection stands for the cache interval, Beta stays cached.
        for _ in 0..<4 {
            clock.advance(120)
            await store.refresh()
            #expect(isSignedOut(snapshot(store, "alpha@example.com")))
            #expect(windows(snapshot(store, "beta@example.com")) == ["5h": 70, "week": 10])
        }
        #expect(apiCalls("c0dea1") == 2 && apiCalls("c0deb2") == 2)

        // Once the proxy observes Alpha working again after the rejection, that newer value shows.
        state.with { state in
            state.files[8317]?[0] = Self.codex("c0dea1", email: "alpha@example.com", workspace: "ws-alpha",
                                               observedAt: clock.now, fivePercent: 7)
        }
        await store.refresh()
        #expect(windows(snapshot(store, "alpha@example.com")) == ["5h": 7, "week": 7])
        #expect(apiCalls("c0dea1") == 2)
    }

    @Test func transientFailureKeepsLastLimitsVisiblyStaleAndRetriesOnTime() async throws {
        serveTwoCodexAccounts()
        let (controller, store) = await connected()
        defer { withExtendedLifetime(controller) {} }
        await store.refresh()
        #expect(isLoaded(snapshot(store, "alpha@example.com")))

        // An old observation must not pass for a current value.
        state.with { state in
            state.usage["c0dea1"] = (503, "{}")
            state.files[8317]?[0] = Self.codex("c0dea1", email: "alpha@example.com", workspace: "ws-alpha",
                                               observedAt: clock.now.addingTimeInterval(-3600), fivePercent: 1)
        }
        clock.advance(601)
        await store.refresh()
        let alpha = snapshot(store, "alpha@example.com")
        #expect(isStale(alpha))
        #expect(windows(alpha) == ["5h": 20, "week": 40])
        #expect(apiCalls("c0dea1") == 2)

        clock.advance(30)
        await store.refresh()
        #expect(apiCalls("c0dea1") == 2)
        #expect(isStale(snapshot(store, "alpha@example.com")))

        state.with { $0.usage["c0dea1"] = Self.usage(five: 25, fiveReset: 1, week: 41, weekReset: 2) }
        clock.advance(31)
        await store.refresh()
        #expect(apiCalls("c0dea1") == 3)
        #expect(windows(snapshot(store, "alpha@example.com")) == ["5h": 25, "week": 41])
        #expect(isLoaded(snapshot(store, "alpha@example.com")))
    }

    // MARK: Outage and rediscovery

    @Test func outageAndRediscoveryKeepConfiguredAccountsUntilRecovery() async throws {
        serveTwoCodexAccounts()
        // Alpha's token is already rejected: it must not get old limits back during the outage.
        state.with { $0.usage["c0dea1"] = (401, "{}") }
        let (controller, store) = await connected()
        await store.refresh()
        #expect(isSignedOut(snapshot(store, "alpha@example.com")))
        #expect(isLoaded(snapshot(store, "beta@example.com")))

        // The proxy goes away.
        fake.down = true
        reachable.set(.standard, false)
        await store.refresh()
        #expect(controller.phase == .failed(.notRunning))
        let refusedAfterFailure = fake.refused

        // Rediscovery does not find it, then the panel keeps refreshing.
        await controller.refresh()
        #expect(controller.phase == .notFound)
        for _ in 0..<3 {
            clock.advance(120)
            await store.refresh()
            #expect(store.snapshots.count == 2)
            #expect(isStale(snapshot(store, "beta@example.com")))
            #expect(windows(snapshot(store, "beta@example.com")) == ["5h": 70, "week": 10])
            #expect(snapshot(store, "alpha@example.com")?.state.limits == nil)
        }
        // Rechecks probe without the key first: nothing was sent to the dead port.
        #expect(fake.refused == refusedAfterFailure)

        // It comes back.
        fake.down = false
        reachable.set(.standard, true)
        state.with { $0.usage["c0deb2"] = Self.usage(five: 72, fiveReset: 1, week: 11, weekReset: 2) }
        clock.advance(600)
        await store.refresh()
        #expect(controller.phase == .connected)
        #expect(isLoaded(snapshot(store, "beta@example.com")))
        #expect(windows(snapshot(store, "beta@example.com")) == ["5h": 72, "week": 11])
        #expect(isSignedOut(snapshot(store, "alpha@example.com")))
    }

    @Test func forgettingTheKeyOrSwitchingProxyDropsAccounts() async throws {
        serveTwoCodexAccounts()
        let secrets = FakeCLIProxySecrets("k")
        secrets.set("k2", for: Self.second)
        state.with { $0.files[9001] = [Self.codex("0ther9", email: "gamma@example.com", workspace: "ws-g")] }
        let (controller, store) = await connected(secrets)
        await store.refresh()
        #expect(store.snapshots.count == 2)

        // A switch while the old proxy is down still drops its accounts.
        fake.down = true
        await store.refresh()
        fake.down = false
        reachable.set(Self.second, true)
        await controller.connect(address: "127.0.0.1:9001")
        #expect(controller.endpoint == Self.second)
        await store.refresh()
        #expect(store.snapshots.values.map(\.account.label) == ["gamma@example.com"])

        await controller.forgetKey()
        await store.refresh()
        #expect(store.snapshots.isEmpty)
    }

    // MARK: Switching proxies while reads are in flight

    @Test func newConnectionRefreshesWhileTheOldReadIsInFlight() async throws {
        serveTwoCodexAccounts()
        let secrets = FakeCLIProxySecrets("k")
        secrets.set("k2", for: Self.second)
        state.with { $0.files[9001] = [Self.codex("0ther9", email: "gamma@example.com", workspace: "ws-g")] }
        reachable.set(Self.second, true)
        let (controller, store) = await connected(secrets)

        fake.hold("GET :8317/v8/management/credentials")
        let refresh = Task { await store.refresh() }
        await fake.waitUntilParked("GET :8317/v8/management/credentials")

        // The user picks the other proxy while the first listing is still out.
        await controller.connect(address: "127.0.0.1:9001")
        #expect(controller.phase == .connected)
        fake.release("GET :8317/v8/management/credentials")
        await refresh.value

        #expect(controller.accounts.map(\.email) == ["gamma@example.com"])
        #expect(store.snapshots.values.map(\.account.label) == ["gamma@example.com"])
        // The stale answer did not reach the quota reader either.
        #expect(apiCalls("c0dea1") == 0 && apiCalls("c0deb2") == 0)
    }

    @Test func actionsFromTheOldConnectionAreRefusedOrDropped() async throws {
        serveTwoCodexAccounts()
        let secrets = FakeCLIProxySecrets("k")
        secrets.set("k2", for: Self.second)
        state.with {
            $0.files[9001] = [Self.codex("0ther9", email: "gamma@example.com", workspace: "ws-g")]
            $0.deleteStatus[9001] = 401
        }
        reachable.set(Self.second, true)
        let (controller, _) = await connected(secrets)
        _ = try await controller.backgroundAccounts()
        let alpha = try #require(controller.accounts.first)

        await controller.connect(address: "127.0.0.1:9001")
        await controller.disconnect(alpha)
        #expect(controller.notice == "This account is no longer available")
        #expect(fake.count("DELETE /v8/management/credentials") == 0)

        // A result that comes back after the user switched away is dropped.
        _ = try await controller.backgroundAccounts()
        let gamma = try #require(controller.accounts.first)
        fake.hold("DELETE :9001/v8/management/credentials")
        let pending = Task { await controller.disconnect(gamma) }
        await fake.waitUntilParked("DELETE :9001/v8/management/credentials")
        await controller.connect(address: "127.0.0.1:8317")
        #expect(controller.phase == .connected)
        fake.release("DELETE :9001/v8/management/credentials")
        await pending.value
        #expect(controller.phase == .connected)
        #expect(controller.notice == nil)
        #expect(controller.endpoint == .standard)
    }

    // MARK: Sign-in lifecycle

    @Test func signInKeepsRunningUntilCancelledOrTheConnectionChanges() async throws {
        serveTwoCodexAccounts()
        let secrets = FakeCLIProxySecrets("k")
        secrets.set("k2", for: Self.second)
        reachable.set(Self.second, true)
        let opened = Opened()
        let controller = CLIProxyController(environment: environment(secrets: secrets, opened: opened))
        await controller.refresh()

        controller.startLogin(.codex)
        try await waitFor { controller.login?.phase == .waiting }
        // Many polls later (Settings hidden behind the browser), it is still waiting.
        let polls = fake.count("GET /v8/management/oauth/status")
        try await waitFor { fake.count("GET /v8/management/oauth/status") >= polls + 5 }
        #expect(controller.login?.phase == .waiting)
        #expect(opened.urls.count == 1)

        // Choosing another proxy ends it on the proxy that started it.
        await controller.connect(address: "127.0.0.1:9001")
        #expect(controller.login == nil)
        try await waitFor { fake.requests.contains { $0.method == "DELETE" && $0.url.path == "/v8/management/oauth/session" } }
        let cancel = try #require(fake.requests.first { $0.url.path == "/v8/management/oauth/session" })
        #expect(cancel.url.port == 8317)
        #expect(cancel.url.query == "state=st-8317")

        // An explicit cancel ends it too.
        controller.startLogin(.codex)
        try await waitFor { controller.login?.phase == .waiting }
        controller.cancelLogin()
        #expect(controller.login == nil)
        try await waitFor { fake.requests.contains { $0.url.query == "state=st-9001" && $0.method == "DELETE" } }
    }

    @Test func signInTimesOutAndTellsTheProxy() async throws {
        serveTwoCodexAccounts()
        let controller = CLIProxyController(environment: environment(secrets: FakeCLIProxySecrets("k"),
                                                                    loginTimeout: .milliseconds(60)))
        await controller.refresh()
        controller.startLogin(.codex)
        try await waitFor { if case .failed = controller.login?.phase { true } else { false } }
        #expect(controller.login?.phase == .failed("Sign-in timed out. Try again."))
        try await waitFor { fake.count("DELETE /v8/management/oauth/session") == 1 }
    }

    // MARK: Request budget on connect

    @Test func connectingReadsCredentialsOnceAndLimitsOncePerAccount() async throws {
        serveTwoCodexAccounts()
        let secrets = FakeCLIProxySecrets()
        let controller = CLIProxyController(environment: environment(secrets: secrets))
        let store = AccountStore(sources: [controller.accountSource()])
        await controller.refresh()
        #expect(controller.phase == .needsKey)
        controller.onAccountsChanged = { Task { await store.refresh() } }
        await controller.storeKey("k")
        try await waitFor { store.snapshots.count == 2 && store.snapshots.values.allSatisfy { isLoaded($0) } }
        #expect(fake.count("GET /v8/management/server/server-id") == 1)
        #expect(fake.count("GET /v8/management/config/routing") == 1)
        #expect(fake.count("GET /v8/management/credentials") == 1)
        #expect(fake.count("POST /v8/management/requests/api-call") == 2)

        // Within the cache interval a refresh lists accounts again but asks no provider.
        let listed = fake.count("GET /v8/management/credentials")
        clock.advance(120)
        await store.refresh()
        #expect(fake.count("GET /v8/management/credentials") == listed + 1)
        #expect(fake.count("POST /v8/management/requests/api-call") == 2)
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                Issue.record("condition not met in time")
                return
            }
            try await Task.sleep(for: .milliseconds(3))
        }
    }
}
