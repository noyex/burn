import Foundation
import Testing
@testable import Burn

/// The controller and account adapter against a scripted proxy: no network, Keychain or Homebrew.
@MainActor
struct CLIProxyIntegrationTests {
    let fake = FakeCLIProxyTransport()

    final class FakeService: CLIProxyServiceControl, @unchecked Sendable {
        var install: CLIProxyInstall
        private(set) var ran: [CLIProxyServiceCommand] = []
        init(_ install: CLIProxyInstall = .manual) { self.install = install }
        func detect() async -> CLIProxyInstall { install }
        func run(_ command: CLIProxyServiceCommand, on install: CLIProxyInstall) async throws { ran.append(command) }
    }

    final class Opened: @unchecked Sendable { var urls: [URL] = [] }

    func environment(secrets: FakeCLIProxySecrets, service: FakeService = FakeService(),
                     opened: Opened = Opened(), running: Bool = true, clock: TestClock = TestClock()) -> CLIProxyEnvironment {
        let transport = fake
        let defaults = UserDefaults(suiteName: "burn.tests.cliproxy.\(UUID().uuidString)")!
        return CLIProxyEnvironment(
            configHint: { nil },
            probe: { $0 == .standard && running && !transport.down },
            makeClient: { CLIProxyClient(endpoint: $0, transport: transport, secrets: secrets) },
            service: service,
            openURL: { opened.urls.append($0) },
            openFile: { _ in },
            createConfig: { _, _ in },
            defaults: defaults,
            pollInterval: .milliseconds(5),
            loginTimeout: .seconds(2),
            now: { clock.now })
    }

    func serveConnected() {
        fake.on("GET /v8/management/server/server-id", .init(headers: ["X-CPA-VERSION": "8.1.28"], body: ["server-id": "x"]))
        fake.on("GET /v8/management/credentials", .init(body: CLIProxyFixtures.credentials))
        fake.on("GET /v8/management/config/routing", .init(headers: ["ETag": "\"v1\""],
                                                           body: ["strategy": "fill-first", "session-affinity": false]))
        // Live reads fail in the proxy, so limits come from the observed headers while they are
        // recent (the test clock stands a minute after the Codex observation).
        fake.on("POST /v8/management/requests/api-call", .init(status: 400, body: ["error": "no token"]))
    }

    func managementRequests() -> [CLIProxyHTTPRequest] {
        fake.requests.filter { $0.url.path.hasPrefix("/v8/management") }
    }

    // MARK: Discovery and key

    @Test func noKeyFindsProxyWithoutSendingManagementRequests() async throws {
        let controller = CLIProxyController(environment: environment(secrets: FakeCLIProxySecrets()))
        await controller.refresh()
        #expect(controller.phase == .needsKey)
        #expect(controller.endpoint == .standard)
        #expect(controller.summary == "Add key")
        #expect(managementRequests().isEmpty)
        #expect(try await controller.backgroundAccounts() == nil)
    }

    @Test func notRunningIsReportedAndShowsNoAccounts() async throws {
        let controller = CLIProxyController(environment: environment(secrets: FakeCLIProxySecrets("k"), running: false))
        await controller.refresh()
        #expect(controller.phase == .notFound)
        #expect(controller.summary == "Not running")
        #expect(try await controller.backgroundAccounts() == nil)
    }

    @Test func typedAddressMustBeLoopback() async {
        let controller = CLIProxyController(environment: environment(secrets: FakeCLIProxySecrets("k")))
        await controller.connect(address: "192.168.1.4:8317")
        #expect(controller.notice?.contains("this Mac") == true)
        #expect(fake.requests.isEmpty)
    }

    @Test func storingAKeyConnects() async {
        serveConnected()
        let secrets = FakeCLIProxySecrets()
        let controller = CLIProxyController(environment: environment(secrets: secrets))
        await controller.refresh()
        await controller.storeKey("  fresh-key  ")
        #expect(controller.phase == .connected)
        #expect(controller.server?.version == "8.1.28")
        #expect(try! secrets.managementKey(for: .standard) == "fresh-key")
        #expect(controller.routing?.strategy == .fillFirst)
    }

    @Test func rejectedKeyStopsBackgroundRequests() async throws {
        fake.on("GET /v8/management/server/server-id", .init(status: 401, body: ["error": "invalid management key"]))
        let controller = CLIProxyController(environment: environment(secrets: FakeCLIProxySecrets("wrong")))
        await controller.refresh()
        #expect(controller.phase == .failed(.unauthorized))
        #expect(controller.needsNewKey)
        let before = managementRequests().count
        await #expect(throws: CLIProxyError.unauthorized) { try await controller.backgroundAccounts() }
        await #expect(throws: CLIProxyError.unauthorized) { try await controller.backgroundAccounts() }
        #expect(managementRequests().count == before)
    }

    @Test func managementOffIsActionable() async {
        fake.on("GET /v8/management/server/server-id",
                .init(status: 403, body: ["error": "remote management key not set"]))
        let controller = CLIProxyController(environment: environment(secrets: FakeCLIProxySecrets("k")))
        await controller.refresh()
        #expect(controller.phase == .failed(.managementKeyNotSet))
        #expect(controller.summary == "Management off")
    }

    // MARK: Accounts through the shared cache

    @Test func accountsReachTheSharedCacheWithoutOtherProviders() async throws {
        serveConnected()
        let controller = CLIProxyController(environment: environment(secrets: FakeCLIProxySecrets("k")))
        await controller.refresh()
        let store = AccountStore(sources: [controller.accountSource()])
        await store.refresh()

        let proxied = store.snapshots.values.filter { $0.account.sourceID == CLIProxyAccounts.sourceID }
        #expect(Set(proxied.map(\.account.provider)) == [.codex, .claude, .antigravity])
        #expect(controller.otherAccountCount == 1)

        let codex = try #require(proxied.first { $0.account.provider == .codex })
        #expect(codex.account.label == "dev@example.com")
        #expect(codex.state.limits?.windows.first?.percent == 48)
        let antigravity = try #require(proxied.first { $0.account.provider == .antigravity })
        guard case .failed(let message, _) = antigravity.state else {
            Issue.record("disabled account should fail with a reason")
            return
        }
        #expect(message == CLIProxyAccountError.disabled.errorDescription)
        // The key is never put in a URL, and quota reads use the token placeholder only.
        #expect(!fake.requests.contains { $0.url.absoluteString.contains("k") && $0.url.query?.contains("key") == true })
    }

    @Test func accountsNeedingSignInShowAsSignedOut() {
        let account = CLIProxyAccount(json: ["name": "c.json", "auth_index": "1", "provider": "claude",
                                             "requires_sign_in": true])!
        guard case .tokenExpired = CLIProxyAccounts.blocked(account) as? LimitsError else {
            Issue.record("an account that needs sign-in should read as an expired session")
            return
        }
        let other = CLIProxyAccount(json: ["name": "g.json", "auth_index": "2", "provider": "gemini"])!
        #expect(CLIProxyAccounts.accountID(other) == nil)
    }

    @Test func liveQuotaReadsAreThrottled() async throws {
        let cache = CLIProxyQuotaCache(interval: 600)
        let account = CLIProxyAccount(json: ["name": "c.json", "auth_index": "1", "provider": "codex"])!
        final class Count: @unchecked Sendable { var n = 0 }
        let count = Count()
        let read: @Sendable (CLIProxyAccount) async throws -> CLIProxyQuota = { _ in
            count.n += 1
            return CLIProxyQuota(plan: nil, windows: [], source: .live, fetchedAt: .now)
        }
        _ = try await cache.quota(for: account, read: read)
        _ = try await cache.quota(for: account, read: read)
        #expect(count.n == 1)
        await cache.reset(connection: 1)
        _ = try await cache.quota(for: account, read: read)
        #expect(count.n == 2)
    }

    // MARK: Writes

    @Test func routingConflictIsReportedNotOverwritten() async {
        serveConnected()
        fake.on("PUT /v8/management/config/routing/strategy", .init(status: 412, body: ["error": "etag mismatch"]))
        let controller = CLIProxyController(environment: environment(secrets: FakeCLIProxySecrets("k")))
        await controller.refresh()
        await controller.setStrategy(.roundRobin)
        let put = fake.requests.first { $0.method == "PUT" }
        #expect(put?.headers["If-Match"] == "\"v1\"")
        #expect(controller.notice?.contains("changed meanwhile") == true)
        #expect(controller.routing?.strategy == .fillFirst)
    }

    @Test func disconnectDeletesOnlyThatAccount() async throws {
        serveConnected()
        fake.on("DELETE /v8/management/credentials", .init(body: ["status": "ok"]))
        let controller = CLIProxyController(environment: environment(secrets: FakeCLIProxySecrets("k")))
        var refreshed = 0
        controller.onAccountsChanged = { refreshed += 1 }
        await controller.refresh()
        _ = try await controller.backgroundAccounts()
        let codex = try #require(controller.shownAccounts.first { $0.provider == .codex })
        let before = refreshed
        await controller.disconnect(codex)
        let delete = try #require(fake.requests.first { $0.method == "DELETE" })
        #expect(delete.url.query == "name=codex-dev%40example.com-pro.json")
        #expect(refreshed == before + 1)
    }

    @Test func signInOpensProviderPageAndRefreshesOnSuccess() async throws {
        serveConnected()
        fake.on("POST /v8/management/oauth/auth-url",
                .init(body: ["url": "https://auth.openai.com/oauth/authorize?x=1", "state": "st-1"]))
        fake.on("GET /v8/management/oauth/status", .init(body: ["status": "wait"]), .init(body: ["status": "ok"]))
        let opened = Opened()
        let controller = CLIProxyController(environment: environment(secrets: FakeCLIProxySecrets("k"), opened: opened))
        await controller.refresh()
        await confirmation { changed in
            // The controller marks the sign-in done before it refreshes the accounts,
            // so wait for the refresh callback itself, not for the phase.
            var refreshed = false
            controller.onAccountsChanged = {
                refreshed = true
                changed()
            }
            controller.startLogin(.codex)
            let deadline = ContinuousClock.now + .seconds(5)
            while !refreshed, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        #expect(controller.login?.phase == .done)
        #expect(opened.urls.map(\.host) == ["auth.openai.com"])
    }

    @Test func untrustedSignInPageIsNotOpened() async {
        serveConnected()
        fake.on("POST /v8/management/oauth/auth-url", .init(body: ["url": "https://evil.example/login", "state": "st-1"]))
        let opened = Opened()
        let controller = CLIProxyController(environment: environment(secrets: FakeCLIProxySecrets("k"), opened: opened))
        await controller.refresh()
        controller.startLogin(.codex)
        let deadline = ContinuousClock.now + .seconds(2)
        while controller.login?.phase == .starting, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(opened.urls.isEmpty)
        if case .failed = controller.login?.phase {} else { Issue.record("expected a failed sign-in") }
    }

    // MARK: Local service and setup

    @Test func serviceControlIsOnlyForHomebrewInstalls() async throws {
        #expect(HomebrewCLIProxyService.arguments(.restart) == ["services", "restart", "cliproxyapi"])
        #expect(HomebrewCLIProxyService.arguments(.install) == ["install", "cliproxyapi"])
        let manual = HomebrewCLIProxyService(prefixes: ["/nowhere"], fileExists: { _ in false }, runner: { _, _ in
            Issue.record("must not run anything")
            return 0
        })
        #expect(await manual.detect() == .manual)
        await #expect(throws: CLIProxyServiceError.unsupported) { try await manual.run(.start, on: .manual) }

        final class Calls: @unchecked Sendable { var args: [[String]] = [] }
        let calls = Calls()
        let brew = HomebrewCLIProxyService(prefixes: ["/opt/homebrew"], fileExists: { path in
            path != "/opt/homebrew/etc/cliproxyapi.conf"
        }, listener: { _ in .standard }, verifyService: { _, _ in true }, runner: { _, args in
            calls.args.append(args)
            return 0
        })
        let install = await brew.detect()
        #expect(install.kind == .homebrew)
        #expect(install.configExists == false)
        try await brew.run(.restart, on: install)
        #expect(calls.args.last?.suffix(4) == ["/opt/homebrew/bin/brew", "services", "restart", "cliproxyapi"])
        #expect(calls.args.last?.contains("HOMEBREW_NO_AUTO_UPDATE=1") == true)
    }

    @Test func createConfigNeverOverwrites() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("burn-cliproxy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("cliproxyapi.conf").path
        try "user: config\n".write(toFile: path, atomically: true, encoding: .utf8)
        #expect(throws: CLIProxySetup.ConfigError.exists) { try CLIProxySetup.createConfig(at: path, contents: "x") }
        #expect(try String(contentsOfFile: path, encoding: .utf8) == "user: config\n")

        let fresh = dir.appendingPathComponent("new.conf").path
        let template = CLIProxySetup.configTemplate(port: 8317, managementKey: "mk", apiKey: "ak")
        try CLIProxySetup.createConfig(at: fresh, contents: template)
        #expect(try String(contentsOfFile: fresh, encoding: .utf8) == template)
        #expect(template.contains("host: \"127.0.0.1\""))
        #expect(template.contains("allow-remote: false"))
        let mode = try FileManager.default.attributesOfItem(atPath: fresh)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test func stopMarksProxyOffAndRestartRediscovers() async {
        serveConnected()
        let service = FakeService(CLIProxyInstall(kind: .homebrew, brewPath: "/opt/homebrew/bin/brew",
                                                 configPath: "/x", configExists: true))
        let controller = CLIProxyController(environment: environment(secrets: FakeCLIProxySecrets("k"), service: service))
        await controller.refresh()
        #expect(controller.canManageService)
        await controller.runService(.stop)
        #expect(controller.phase == .failed(.notRunning))
        await controller.runService(.start)
        #expect(service.ran == [.stop, .start])
        #expect(controller.phase == .connected)
    }

    @Test func clientGuidesPointAtLoopback() {
        let guides = CLIProxySetup.clientGuides(endpoint: CLIProxyEndpoint(port: 9001))
        #expect(guides.map(\.id) == ["t3", "claude", "codex"])
        #expect(guides.allSatisfy { $0.snippet.contains("http://127.0.0.1:9001") })
        #expect(!guides.contains { $0.snippet.contains("mk") })
    }
}
