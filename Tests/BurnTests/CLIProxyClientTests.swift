import Foundation
import Testing
@testable import Burn

@MainActor
struct CLIProxyClientTests {
    let fake = FakeCLIProxyTransport()

    func client(key: String? = "mgmt-key") -> CLIProxyClient {
        CLIProxyClient(endpoint: .standard, transport: fake, secrets: FakeCLIProxySecrets(key))
    }

    func accounts() async throws -> [CLIProxyAccount] {
        fake.on("GET /v8/management/credentials", .init(body: CLIProxyFixtures.credentials))
        return try await client().accounts()
    }

    // MARK: Auth

    @Test func noKeyMeansNoRequest() async {
        await #expect(throws: CLIProxyError.missingKey) { try await client(key: nil).accounts() }
        #expect(fake.requests.isEmpty)
    }

    @Test func serverInfoSendsBearerKeyToLoopback() async throws {
        fake.on("GET /v8/management/server/server-id", .init(
            headers: ["X-CPA-VERSION": "8.1.28", "X-CPA-COMMIT": "d5c7cba", "X-CPA-BUILD-DATE": "2026-12-01"],
            body: ["server-id": "20fb88e4-73ab-44db-b5b5-4e7120ba3368"]))
        let info = try await client().serverInfo()
        #expect(info == CLIProxyServerInfo(serverID: "20fb88e4-73ab-44db-b5b5-4e7120ba3368", version: "8.1.28",
                                           commit: "d5c7cba", buildDate: "2026-12-01"))
        let request = try #require(fake.requests.first)
        #expect(request.headers["Authorization"] == "Bearer mgmt-key")
        #expect(request.url.absoluteString == "http://127.0.0.1:8317/v8/management/server/server-id")
    }

    @Test func rejectedKeyIsNotRetriedUntilReplaced() async throws {
        let secrets = FakeCLIProxySecrets("wrong")
        let c = CLIProxyClient(endpoint: .standard, transport: fake, secrets: secrets)
        fake.on("GET /v8/management/credentials", .init(status: 401, body: ["error": "invalid management key"]),
                .init(body: ["files": []]))
        await #expect(throws: CLIProxyError.unauthorized) { try await c.accounts() }
        await #expect(throws: CLIProxyError.unauthorized) { try await c.accounts() }
        #expect(fake.requests.count == 1)

        try await c.storeManagementKey("right", action: CLIProxyUserAction("test"))
        #expect(try await c.accounts().isEmpty)
        #expect(fake.requests.count == 2)
        #expect(fake.requests.last?.headers["Authorization"] == "Bearer right")
    }

    @Test func banAndManagementStatesMapToErrors() async throws {
        fake.on("GET /v8/management/credentials",
                .init(status: 403, body: ["error": "IP banned due to too many failed attempts. Try again in 29m0s"]))
        let c = client()
        await #expect(throws: CLIProxyError.locked("IP banned due to too many failed attempts. Try again in 29m0s")) {
            try await c.accounts()
        }
        await #expect(throws: CLIProxyError.self) { try await c.accounts() }
        #expect(fake.requests.count == 1)

        let other = FakeCLIProxyTransport()
        other.on("GET /v8/management/credentials", .init(status: 403, body: ["error": "remote management key not set"]))
        other.on("GET /v8/management/server/server-id", .init(status: 404, body: Data()))
        let c2 = CLIProxyClient(endpoint: .standard, transport: other, secrets: FakeCLIProxySecrets("k"))
        await #expect(throws: CLIProxyError.managementKeyNotSet) { try await c2.accounts() }
        await #expect(throws: CLIProxyError.managementUnavailable) { try await c2.serverInfo() }
    }

    @Test func concurrentCallsWithAnUntestedKeyCostOneFailedAttempt() async throws {
        fake.on("GET /v8/management/credentials", .init(status: 401, body: ["error": "invalid management key"]))
        let c = client(key: "wrong")
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<6 {
                group.addTask {
                    await #expect(throws: CLIProxyError.unauthorized) { try await c.accounts() }
                }
            }
        }
        #expect(fake.requests.count == 1)
    }

    @Test func acceptedKeyIsNotSerialized() async throws {
        fake.on("GET /v8/management/server/server-id", .init(body: ["server-id": "x"]))
        fake.on("GET /v8/management/credentials", .init(body: ["files": []]))
        let c = client()
        _ = try await c.serverInfo()
        fake.hold("GET /v8/management/credentials")
        let slow = Task { try await c.accounts() }
        await fake.waitUntilParked("GET /v8/management/credentials")
        // A verified key does not wait behind a slow call.
        _ = try await c.serverInfo()
        fake.release("GET /v8/management/credentials")
        _ = try await slow.value
        #expect(fake.count("GET /v8/management/server/server-id") == 2)
    }

    @Test func ipBanIsHonouredForEveryKeyAndLiftsOnTime() async throws {
        let clock = TestClock()
        let secrets = FakeCLIProxySecrets("right")
        let c = CLIProxyClient(endpoint: .standard, transport: fake, secrets: secrets, now: { clock.instant })
        let banned = "IP banned due to too many failed attempts. Try again in 1m30s"
        fake.on("GET /v8/management/credentials", .init(status: 403, body: ["error": banned]), .init(body: ["files": []]))
        await #expect(throws: CLIProxyError.locked(banned)) { try await c.accounts() }
        #expect(await c.isLocked())

        // A new key does not lift an IP ban; nothing is sent until it runs out.
        try await c.storeManagementKey("another", action: CLIProxyUserAction("test"))
        clock.advance(90)
        await #expect(throws: CLIProxyError.locked(banned)) { try await c.accounts() }
        #expect(fake.requests.count == 1)

        clock.advance(2)
        #expect(await !c.isLocked())
        #expect(try await c.accounts().isEmpty)
        #expect(fake.requests.count == 2)
        #expect(fake.requests.last?.headers["Authorization"] == "Bearer another")
    }

    @Test func rejectionAndBanAreToldApart() async throws {
        fake.on("GET /v8/management/credentials",
                .init(status: 403, body: ["error": "remote management disabled"]))
        let c = client()
        await #expect(throws: CLIProxyError.forbidden("remote management disabled")) { try await c.accounts() }
        #expect(await !c.isLocked())
        // A refusal that is not a ban leaves the key usable.
        fake.on("GET /v8/management/server/server-id", .init(body: ["server-id": "x"]))
        _ = try await c.serverInfo()
        #expect(fake.requests.count == 2)
    }

    @Test func banDurationFollowsTheProxyMessage() {
        let prefix = "IP banned due to too many failed attempts. Try again in "
        #expect(CLIProxyClient.banDuration(prefix + "29m59s") == .seconds(1800))
        #expect(CLIProxyClient.banDuration(prefix + "45s") == .seconds(46))
        #expect(CLIProxyClient.banDuration(prefix + "0s") == .seconds(1))
        #expect(CLIProxyClient.banDuration(prefix + "31m0s") == .seconds(1800))
        #expect(CLIProxyClient.banDuration(prefix + "1h0m0s") == .seconds(1800))
        #expect(CLIProxyClient.banDuration("IP banned") == .seconds(1800))
    }

    // MARK: Accounts and models

    @Test func accountsKeepOnlyNonSecretFields() async throws {
        let list = try await accounts()
        #expect(list.count == 4)
        let codex = list[0]
        #expect(codex.provider == .codex)
        #expect(codex.authIndex == "a1b2c3")
        #expect(codex.email == "dev@example.com")
        #expect(codex.codexPlan == "pro")
        #expect(codex.chatGPTAccountID == "acct-123")
        #expect(codex.priority == 2 && codex.weight == 3)
        #expect(codex.lastRefresh == Date(timeIntervalSince1970: 1_797_501_481.5))
        #expect(codex.quotaObservedAt != nil)
        #expect(codex.quotaSignals["x-codex-primary-used-percent"] == "48")

        let claude = list[1]
        #expect(claude.provider == .claude && claude.unavailable && claude.quotaBlocked)
        #expect(claude.nextRetryAfter == Date(timeIntervalSince1970: 1_797_508_800))
        #expect(list[2].provider == .antigravity && list[2].disabled && list[2].projectID == "proj-42")
        #expect(list[3].provider == .other("kimi"))
    }

    @Test func modelsPerAccountAndCatalog() async throws {
        let account = try #require(try await accounts().first)
        fake.on("GET /v8/management/credentials/models", .init(body: ["models": [
            ["id": "gpt-5.5-codex", "display_name": "GPT-5.5 Codex", "type": "codex", "owned_by": "openai"],
            ["id": ""],
        ]]))
        let models = try await client().models(for: account)
        #expect(models == [CLIProxyModel(json: ["id": "gpt-5.5-codex", "display_name": "GPT-5.5 Codex", "owned_by": "openai"])!])
        #expect(fake.requests.last?.url.query == "name=codex-dev%40example.com-pro.json")

        fake.on("GET /v8/management/routing/model-definitions/antigravity",
                .init(body: ["channel": "antigravity", "models": [["id": "gemini-4-neon"]]]))
        #expect(try await client().modelCatalog(for: .antigravity).map(\.id) == ["gemini-4-neon"])
        let before = fake.requests.count
        for bad in ["..", "a/b", "", "A"] {
            await #expect(throws: CLIProxyError.self) { try await client().modelCatalog(for: .other(bad)) }
        }
        #expect(fake.requests.count == before)
    }

    // MARK: Quota

    @Test func codexQuotaGoesThroughApiCallWithTokenPlaceholder() async throws {
        let account = try #require(try await accounts().first)
        let usage = #"{"plan_type":"pro","rate_limit":{"primary_window":{"used_percent":40,"limit_window_seconds":18000,"reset_at":1797990000},"secondary_window":{"used_percent":10,"limit_window_seconds":604800,"reset_at":1798500000}}}"#
        fake.on("POST /v8/management/requests/api-call", .init(body: ["status_code": 200, "header": [:], "body": usage]))
        let quota = try await client().quota(for: account)
        #expect(quota.source == .live && quota.plan == "Pro")
        #expect(quota.windows.map(\.id) == ["5h", "week"])
        #expect(quota.windows[0].percent == 40)

        let sent = try #require(fake.lastJSON())
        #expect(sent["auth_index"] as? String == "a1b2c3")
        #expect(sent["url"] as? String == "https://chatgpt.com/backend-api/wham/usage")
        let header = try #require(sent["header"] as? [String: String])
        #expect(header["Authorization"] == "Bearer $TOKEN$")
        #expect(header["ChatGPT-Account-Id"] == "acct-123")
    }

    @Test func claudeQuotaUsesPlanMetadata() async throws {
        let account = try await accounts()[1]
        let usage = #"{"five_hour":{"utilization":23,"resets_at":"2026-12-17T14:00:00.000000+00:00"},"seven_day":{"utilization":73,"resets_at":null}}"#
        fake.on("POST /v8/management/requests/api-call", .init(body: ["status_code": 200, "body": usage]))
        let quota = try await client().quota(for: account)
        #expect(quota.plan == "Max 20x")
        #expect(quota.windows.map(\.id) == ["5h", "week"])
        #expect(fake.lastJSON()?["url"] as? String == "https://api.anthropic.com/api/oauth/usage")
    }

    @Test func antigravityFallsBackToModelQuotas() async throws {
        let account = try await accounts()[2]
        let models = #"{"models":{"gemini-4-neon":{"modelProvider":"MODEL_PROVIDER_GOOGLE","quotaInfo":{"remainingFraction":0.25,"resetTime":"2026-12-17T15:00:00Z"}}}}"#
        fake.on("POST /v8/management/requests/api-call",
                .init(body: ["status_code": 500, "body": "{}"]),
                .init(body: ["status_code": 200, "body": models]))
        let quota = try await client().quota(for: account)
        #expect(quota.windows.first?.id == "quota")
        #expect(quota.windows.first?.percent == 75)
        let urls = fake.requests.compactMap { r in
            r.body.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }?["url"] as? String
        }
        #expect(urls == [CLIProxyQuotaReader.antigravitySummaryURL, CLIProxyQuotaReader.antigravityModelsURL])
        let data = try #require(fake.lastJSON()?["data"] as? String)
        #expect(data.contains("proj-42"))
    }

    @Test func upstreamRejectionEndsTheReadWithoutObservedValues() async throws {
        let account = try await accounts()[1]
        fake.on("POST /v8/management/requests/api-call", .init(body: ["status_code": 401, "body": "{}"]))
        await #expect(throws: CLIProxyError.accountUnauthorized) { try await client().quota(for: account) }

        // Antigravity has a second route; a rejected token must not be tried on it.
        let antigravity = try await accounts()[2]
        let before = fake.count("POST /v8/management/requests/api-call")
        fake.on("POST /v8/management/requests/api-call", .init(body: ["status_code": 403, "body": "{}"]))
        await #expect(throws: CLIProxyError.accountUnauthorized) { try await client().quota(for: antigravity) }
        #expect(fake.count("POST /v8/management/requests/api-call") == before + 1)

        // The proxy failing the call is a plain failure too: the cache decides about observed values.
        let other = FakeCLIProxyTransport()
        other.on("GET /v8/management/credentials", .init(body: CLIProxyFixtures.credentials))
        other.on("POST /v8/management/requests/api-call", .init(status: 400, body: ["error": "auth token not found"]))
        let c2 = CLIProxyClient(endpoint: .standard, transport: other, secrets: FakeCLIProxySecrets("k"))
        await #expect(throws: CLIProxyError.http(400, "auth token not found")) {
            try await c2.quota(for: try await c2.accounts()[1])
        }

        let unknown = try await accounts()[3]
        await #expect(throws: CLIProxyError.quotaUnsupported) { try await client().quota(for: unknown) }
    }

    @Test func observedCodexSignals() async throws {
        let account = try await accounts()[0]
        let quota = try #require(CLIProxyQuotaReader.observed(account))
        #expect(quota.plan == "Pro")
        #expect(quota.windows.map(\.id) == ["5h", "week"])
        #expect(quota.windows[0].resetsAt == account.quotaObservedAt!.addingTimeInterval(600))
        #expect(quota.windows[1].resetsAt == Date(timeIntervalSince1970: 1_798_000_000))
        #expect(CLIProxyQuotaReader.observed(try await accounts()[2]) == nil)
    }

    // MARK: OAuth

    @Test func loginOpensOnlyProviderSignInPages() async throws {
        fake.on("POST /v8/management/oauth/auth-url",
                .init(body: ["status": "ok", "url": "https://auth.openai.com/oauth/authorize?state=s1", "state": "s1-AbC_9"]),
                .init(body: ["status": "ok", "url": "https://evil.example/login", "state": "s2"]),
                .init(body: ["status": "ok", "url": "http://auth.openai.com/oauth/authorize", "state": "s3"]))
        let c = client()
        let action = CLIProxyUserAction("test")
        let session = try await c.startLogin(.codex, action: action)
        #expect(session.state == "s1-AbC_9" && session.url.host == "auth.openai.com")
        let sent = try #require(fake.lastJSON())
        #expect(sent["provider"] as? String == "codex" && sent["is_webui"] as? Bool == true)

        await #expect(throws: CLIProxyError.untrustedLoginURL) { try await c.startLogin(.codex, action: action) }
        await #expect(throws: CLIProxyError.untrustedLoginURL) { try await c.startLogin(.codex, action: action) }
        await #expect(throws: CLIProxyError.self) { try await c.startLogin(.other("kimi"), action: action) }
    }

    @Test func loginRecoveryTargetsAccount() async throws {
        let account = try await accounts()[1]
        fake.on("POST /v8/management/oauth/auth-url",
                .init(body: ["status": "ok", "url": "https://claude.ai/oauth/authorize?x=1", "state": "abc"]))
        _ = try await client().startLogin(.claude, recovering: account, action: CLIProxyUserAction("test"))
        #expect(fake.lastJSON()?["name"] as? String == "claude-max.json")
    }

    @Test func loginStatusAndCancel() async throws {
        fake.on("GET /v8/management/oauth/status",
                .init(body: ["status": "wait"]),
                .init(body: ["status": "ok", "auth_id": "codex-new.json", "saved": true]),
                .init(body: ["status": "error", "error": "Authentication failed\n"]))
        let c = client()
        #expect(try await c.loginStatus(state: "abc") == .waiting)
        #expect(try await c.loginStatus(state: "abc") == .completed(authID: "codex-new.json"))
        #expect(try await c.loginStatus(state: "abc") == .failed("Authentication failed"))
        #expect(fake.requests.last?.url.query == "state=abc")

        await #expect(throws: CLIProxyError.self) { try await c.loginStatus(state: "a b&x=1") }
        #expect(fake.requests.count == 3)

        fake.on("DELETE /v8/management/oauth/session", .init(body: ["status": "ok"]))
        try await c.cancelLogin(state: "abc", action: CLIProxyUserAction("test"))
        #expect(fake.requests.last?.method == "DELETE")
    }

    // MARK: Account management

    @Test func accountWritesSendOnlyWhatTheyNeed() async throws {
        let account = try await accounts()[0]
        let c = client()
        let action = CLIProxyUserAction("test")
        fake.on("PATCH /v8/management/credentials/status", .init(body: ["status": "ok", "disabled": true]))
        try await c.setDisabled(true, account: account, action: action)
        #expect(fake.lastJSON()?["disabled"] as? Bool == true)
        #expect(fake.lastJSON()?["name"] as? String == account.name)

        fake.on("DELETE /v8/management/credentials", .init(body: ["status": "ok"]))
        try await c.delete(account, action: action)
        #expect(fake.requests.last?.url.query == "name=codex-dev%40example.com-pro.json")

        fake.on("PATCH /v8/management/credentials/fields", .init(body: ["status": "ok"]))
        try await c.setRouting(priority: 1, weight: 5, account: account, action: action)
        #expect(Set(fake.lastJSON()?.keys ?? [:].keys) == ["name", "priority", "weight"])
        await #expect(throws: CLIProxyError.self) {
            try await c.setRouting(priority: nil, weight: 2_000_000, account: account, action: action)
        }

        fake.on("POST /v8/management/routing/cooldown/reset", .init(body: ["status": "ok", "auth_index": "a1b2c3"]))
        try await c.resetCooldown(account, action: action)
        #expect(fake.lastJSON()?["auth_index"] as? String == "a1b2c3")

        let wildcard = try #require(CLIProxyAccount(json: ["name": "*", "auth_index": "1", "provider": "codex"]))
        let before = fake.requests.count
        await #expect(throws: CLIProxyError.self) { try await c.delete(wildcard, action: action) }
        #expect(fake.requests.count == before)
    }

    // MARK: Routing

    @Test func routingReadAndGuardedWrites() async throws {
        fake.on("GET /v8/management/config/routing", .init(
            headers: ["ETag": "\"sha-1\""],
            body: ["strategy": "ff", "session-affinity": true, "session-affinity-ttl": "30m"]))
        let c = client()
        let routing = try await c.routing()
        #expect(routing == CLIProxyRouting(strategy: .fillFirst, sessionAffinity: true, sessionAffinityTTL: "30m", etag: "\"sha-1\""))

        let action = CLIProxyUserAction("test")
        fake.on("PUT /v8/management/config/routing/strategy",
                .init(headers: ["ETag": "\"sha-2\""], body: ["status": "ok", "config-version": 8]),
                .init(status: 412, body: ["error": "precondition_failed"]))
        #expect(try await c.setStrategy(.weightedRoundRobin, etag: routing.etag, action: action) == "\"sha-2\"")
        let put = try #require(fake.requests.last)
        #expect(put.headers["If-Match"] == "\"sha-1\"")
        #expect(String(data: put.body!, encoding: .utf8) == "\"weighted-round-robin\"")
        await #expect(throws: CLIProxyError.conflict) {
            try await c.setStrategy(.fillFirst, etag: routing.etag, action: action)
        }

        fake.on("PUT /v8/management/config/routing/session-affinity", .init(body: ["status": "ok"]))
        try await c.setSessionAffinity(false, etag: nil, action: action)
        #expect(String(data: fake.requests.last!.body!, encoding: .utf8) == "false")

        fake.on("PUT /v8/management/config/routing/session-affinity-ttl", .init(body: ["status": "ok"]))
        try await c.setSessionAffinityTTL("2h30m", etag: nil, action: action)
        await #expect(throws: CLIProxyError.self) { try await c.setSessionAffinityTTL("1 day", etag: nil, action: action) }
    }

    @Test func routingDefaultsWhenSectionMissing() async throws {
        fake.on("GET /v8/management/config/routing", .init(status: 404, body: ["error": "not_found"]))
        let routing = try await client().routing()
        #expect(routing.strategy == .roundRobin && !routing.sessionAffinity && routing.etag == nil)
    }

    @Test func affinityRelease() async throws {
        let account = try await accounts()[0]
        fake.on("DELETE /v8/management/routing/session-affinity",
                .init(body: ["status": "ok", "auth_index": "a1b2c3", "removed": 3, "active": true]))
        let c = client()
        let action = CLIProxyUserAction("test")
        #expect(try await c.releaseAffinity(of: account, action: action) == CLIProxyAffinityRelease(removed: 3, active: true))
        #expect(fake.requests.last?.url.query == "auth_index=a1b2c3")
        _ = try await c.releaseAffinity(sessionID: "sess-1", action: action)
        #expect(fake.requests.last?.url.query == "session_id=sess-1")
    }

    @Test func strategyAliasesMatchProxy() {
        #expect(CLIProxyRoutingStrategy(normalizing: "") == .roundRobin)
        #expect(CLIProxyRoutingStrategy(normalizing: "RR") == .roundRobin)
        #expect(CLIProxyRoutingStrategy(normalizing: "wrr") == .weightedRoundRobin)
        #expect(CLIProxyRoutingStrategy(normalizing: "fillfirst") == .fillFirst)
        #expect(CLIProxyRoutingStrategy(normalizing: "random") == nil)
    }

    @Test func goTimestampsWithNanoseconds() {
        #expect(CLIProxyDate.parse("2026-12-17T10:00:00.123456789Z") == Date(timeIntervalSince1970: 1_797_501_600.123))
        #expect(CLIProxyDate.parse("2026-12-17T10:00:00Z") == Date(timeIntervalSince1970: 1_797_501_600))
        #expect(CLIProxyDate.parse("2026-12-17T11:00:00.5+01:00") == Date(timeIntervalSince1970: 1_797_501_600.5))
        #expect(CLIProxyDate.parse("nope") == nil)
    }
}
