import CryptoKit
import Foundation

/// Client for one local CLIProxyAPI's management API (v8, `/v8/management`), checked against
/// CLIProxyAPI 8.1.28. See docs/cliproxy-backend.md for every route it calls.
///
/// Reads may run in the background. Every call that changes the proxy takes a
/// `CLIProxyUserAction`, which only UI code on the main actor can make.
actor CLIProxyClient {
    nonisolated let endpoint: CLIProxyEndpoint
    private let transport: CLIProxyTransport
    private let secrets: CLIProxySecretStore
    /// SHA-256 of the last key the proxy rejected. The same key is not sent again: five failures
    /// ban this client for 30 minutes. A different key (the user stored a new one) clears it.
    private var rejectedKeyDigest: Data?
    private var lockedMessage: String?

    init(endpoint: CLIProxyEndpoint, transport: CLIProxyTransport = URLSessionCLIProxyTransport(),
         secrets: CLIProxySecretStore = KeychainCLIProxySecretStore()) {
        self.endpoint = endpoint
        self.transport = transport
        self.secrets = secrets
    }

    // MARK: - Key

    /// Stores a new management key (from the user) and lifts a previous rejection.
    func storeManagementKey(_ key: String, action: CLIProxyUserAction) throws {
        try secrets.setManagementKey(CLIProxyManagementKey.validated(key), for: endpoint)
        rejectedKeyDigest = nil
        lockedMessage = nil
    }

    func removeManagementKey(action: CLIProxyUserAction) throws {
        try secrets.removeManagementKey(for: endpoint)
        rejectedKeyDigest = nil
        lockedMessage = nil
    }

    func hasManagementKey() -> Bool {
        (try? secrets.managementKey(for: endpoint)) != nil
    }

    // MARK: - Reads

    /// Checks the server and the key; returns version and server id.
    func serverInfo() async throws -> CLIProxyServerInfo {
        let response = try await authorized("GET", "/v8/management/server/server-id")
        let json = try object(response.body)
        return CLIProxyServerInfo(
            serverID: (json["server-id"] as? String) ?? response.header("x-cpa-server-id"),
            version: response.header("x-cpa-version"),
            commit: response.header("x-cpa-commit"),
            buildDate: response.header("x-cpa-build-date"))
    }

    func accounts() async throws -> [CLIProxyAccount] {
        let json = try object(try await authorized("GET", "/v8/management/credentials").body)
        return (json["files"] as? [[String: Any]] ?? []).compactMap(CLIProxyAccount.init(json:))
    }

    /// Models this account serves right now (the proxy's live registry for the credential).
    func models(for account: CLIProxyAccount) async throws -> [CLIProxyModel] {
        let json = try object(try await authorized("GET", "/v8/management/credentials/models",
                                                   query: [("name", account.name)]).body)
        return (json["models"] as? [[String: Any]] ?? []).compactMap(CLIProxyModel.init(json:))
    }

    /// The proxy's model catalog for a provider, independent of any account.
    func modelCatalog(for provider: CLIProxyProvider) async throws -> [CLIProxyModel] {
        // The name may come from the server (`.other`), so it must not be able to change the path.
        let channel = provider.apiName
        guard !channel.isEmpty, channel.count <= 64,
              channel.unicodeScalars.allSatisfy({ ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" })
        else { throw CLIProxyError.invalidArgument("Unknown provider") }
        let json = try object(try await authorized("GET", "/v8/management/routing/model-definitions/\(channel)").body)
        return (json["models"] as? [[String: Any]] ?? []).compactMap(CLIProxyModel.init(json:))
    }

    /// Reads the account's limits from its provider, through the proxy (see `CLIProxyQuotaReader`).
    /// Falls back to the headers the proxy last observed when the live read yields nothing.
    func quota(for account: CLIProxyAccount) async throws -> CLIProxyQuota {
        let calls = CLIProxyQuotaReader.calls(for: account)
        guard !calls.isEmpty, !account.authIndex.isEmpty else { throw CLIProxyError.quotaUnsupported }
        var lastError: CLIProxyError?
        for call in calls {
            var payload: [String: Any] = [
                "auth_index": account.authIndex, "method": call.method, "url": call.url, "header": call.headers,
            ]
            if let body = call.body { payload["data"] = body }
            let requestedAt = Date.now
            let wrapper: [String: Any]
            do {
                wrapper = try object(try await authorized("POST", "/v8/management/requests/api-call", json: payload).body)
            } catch let error as CLIProxyError {
                // The proxy could not make the call (e.g. 400: no token for this account). Try the
                // next call or the observed headers; key, connection and lockout errors still throw.
                guard case .http = error else { throw error }
                lastError = error
                continue
            }
            let status = jsonDouble(wrapper["status_code"]).map { Int($0) } ?? 0
            if status == 401 || status == 403 { lastError = .accountUnauthorized; continue }
            guard status == 200 else { lastError = .upstream(status); continue }
            guard let text = wrapper["body"] as? String,
                  let inner = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
            else { lastError = .badResponse; continue }
            if let quota = CLIProxyQuotaReader.parse(inner, for: account, call: call, requestedAt: requestedAt) {
                return quota
            }
            lastError = .badResponse
        }
        if let observed = CLIProxyQuotaReader.observed(account) { return observed }
        throw lastError ?? CLIProxyError.badResponse
    }

    func routing() async throws -> CLIProxyRouting {
        do {
            let response = try await authorized("GET", "/v8/management/config/routing")
            let json = try object(response.body)
            let raw = json["strategy"] as? String ?? ""
            return CLIProxyRouting(
                strategy: CLIProxyRoutingStrategy(normalizing: raw),
                sessionAffinity: json["session-affinity"] as? Bool ?? false,
                sessionAffinityTTL: (json["session-affinity-ttl"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                etag: response.header("etag"))
        } catch CLIProxyError.notFound {
            // No `routing` section in the file: the proxy runs on its defaults.
            return CLIProxyRouting(strategy: .roundRobin, sessionAffinity: false, sessionAffinityTTL: nil, etag: nil)
        }
    }

    func loginStatus(state: String) async throws -> CLIProxyLoginStatus {
        try Self.validateState(state)
        let json = try object(try await authorized("GET", "/v8/management/oauth/status", query: [("state", state)]).body)
        switch json["status"] as? String {
        case "ok": return .completed(authID: json["auth_id"] as? String)
        case "wait": return .waiting
        case "error": return .failed(Self.clean(json["error"] as? String) ?? "Sign-in failed")
        default: throw CLIProxyError.badResponse
        }
    }

    // MARK: - Writes (user actions only)

    /// Starts a provider sign-in in the proxy. Open `url` in the browser, then poll `loginStatus`.
    /// With `recovering`, the proxy only accepts the same account and refreshes that credential.
    func startLogin(_ provider: CLIProxyProvider, recovering account: CLIProxyAccount? = nil,
                    action: CLIProxyUserAction) async throws -> CLIProxyLoginSession {
        guard let hosts = Self.loginHosts[provider.apiName] else {
            throw CLIProxyError.invalidArgument("Sign-in is not supported for this provider")
        }
        // `is_webui` makes the proxy listen for the provider's fixed localhost callback and forward
        // it to itself, which is what a desktop app on the same machine needs.
        var body: [String: Any] = ["provider": provider.apiName, "is_webui": true]
        if let account { body["name"] = account.name }
        let json = try object(try await authorized("POST", "/v8/management/oauth/auth-url", json: body).body)
        guard let state = json["state"] as? String, (try? Self.validateState(state)) != nil,
              let raw = json["url"] as? String, let url = URL(string: raw)
        else { throw CLIProxyError.badResponse }
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              let host = url.host?.lowercased(), hosts.contains(host)
        else { throw CLIProxyError.untrustedLoginURL }
        return CLIProxyLoginSession(provider: provider, url: url, state: state)
    }

    func cancelLogin(state: String, action: CLIProxyUserAction) async throws {
        try Self.validateState(state)
        _ = try await authorized("DELETE", "/v8/management/oauth/session", query: [("state", state)])
    }

    func setDisabled(_ disabled: Bool, account: CLIProxyAccount, action: CLIProxyUserAction) async throws {
        var body: [String: Any] = ["name": try Self.credentialName(account), "disabled": disabled]
        if !account.authIndex.isEmpty { body["auth_index"] = account.authIndex }
        _ = try await authorized("PATCH", "/v8/management/credentials/status", json: body)
    }

    /// Deletes one credential file from the proxy. Never sends `all`.
    func delete(_ account: CLIProxyAccount, action: CLIProxyUserAction) async throws {
        _ = try await authorized("DELETE", "/v8/management/credentials", query: [("name", try Self.credentialName(account))])
    }

    /// Sets routing priority and/or weight (`weighted-round-robin`). Only these two fields are
    /// ever patched; the endpoint accepts arbitrary metadata otherwise.
    func setRouting(priority: Int?, weight: Int?, account: CLIProxyAccount, action: CLIProxyUserAction) async throws {
        var body: [String: Any] = ["name": try Self.credentialName(account)]
        if let priority { body["priority"] = priority }
        if let weight {
            guard (0...1_000_000).contains(weight) else { throw CLIProxyError.invalidArgument("Weight must be 0 to 1000000") }
            body["weight"] = weight
        }
        guard body.count > 1 else { return }
        _ = try await authorized("PATCH", "/v8/management/credentials/fields", json: body)
    }

    /// Clears the account's cooldown so routing may pick it again.
    func resetCooldown(_ account: CLIProxyAccount, action: CLIProxyUserAction) async throws {
        guard !account.authIndex.isEmpty else { throw CLIProxyError.invalidArgument("Account has no index") }
        _ = try await authorized("POST", "/v8/management/routing/cooldown/reset", json: ["auth_index": account.authIndex])
    }

    /// Saves the routing strategy in the proxy config. Pass the `etag` from `routing()`; if the
    /// config changed since, this throws `.conflict` instead of overwriting.
    /// Note: the first v8 config write migrates the proxy's config file to the v8 layout.
    @discardableResult
    func setStrategy(_ strategy: CLIProxyRoutingStrategy, etag: String?, action: CLIProxyUserAction) async throws -> String? {
        try await writeConfig("/v8/management/config/routing/strategy", value: strategy.rawValue, etag: etag)
    }

    @discardableResult
    func setSessionAffinity(_ enabled: Bool, etag: String?, action: CLIProxyUserAction) async throws -> String? {
        try await writeConfig("/v8/management/config/routing/session-affinity", value: enabled, etag: etag)
    }

    /// `ttl` is a Go duration such as `30m`, `1h` or `2h30m`.
    @discardableResult
    func setSessionAffinityTTL(_ ttl: String, etag: String?, action: CLIProxyUserAction) async throws -> String? {
        guard ttl.range(of: #"^([0-9]+(\.[0-9]+)?(ns|us|µs|ms|s|m|h))+$"#, options: .regularExpression) != nil else {
            throw CLIProxyError.invalidArgument("Use a duration such as 30m or 1h")
        }
        return try await writeConfig("/v8/management/config/routing/session-affinity-ttl", value: ttl, etag: etag)
    }

    /// Releases every session pinned to this account; their next requests pick again.
    func releaseAffinity(of account: CLIProxyAccount, action: CLIProxyUserAction) async throws -> CLIProxyAffinityRelease {
        let query = account.authIndex.isEmpty ? [("name", try Self.credentialName(account))] : [("auth_index", account.authIndex)]
        return try affinityRelease(try await authorized("DELETE", "/v8/management/routing/session-affinity", query: query))
    }

    func releaseAffinity(sessionID: String, action: CLIProxyUserAction) async throws -> CLIProxyAffinityRelease {
        let id = sessionID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, id.count <= 512 else { throw CLIProxyError.invalidArgument("Invalid session id") }
        return try affinityRelease(try await authorized("DELETE", "/v8/management/routing/session-affinity",
                                                        query: [("session_id", id)]))
    }

    // MARK: - Plumbing

    /// Sign-in hosts per provider, from CLIProxyAPI's OAuth constants. A local process posing as
    /// the proxy cannot make Burn open anything else.
    static let loginHosts: [String: Set<String>] = [
        "claude": ["claude.ai"],
        "codex": ["auth.openai.com"],
        "antigravity": ["accounts.google.com"],
    ]

    private func writeConfig(_ path: String, value: Any, etag: String?) async throws -> String? {
        let body = try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
        var headers = ["Content-Type": "application/json"]
        if let etag { headers["If-Match"] = etag }
        return try await authorized("PUT", path, body: body, headers: headers).header("etag")
    }

    private func affinityRelease(_ response: CLIProxyHTTPResponse) throws -> CLIProxyAffinityRelease {
        let json = try object(response.body)
        return CLIProxyAffinityRelease(removed: jsonDouble(json["removed"]).map { Int($0) } ?? 0,
                                       active: json["active"] as? Bool ?? false)
    }

    private func authorized(_ method: String, _ path: String, query: [(String, String)] = [],
                            json: [String: Any]) async throws -> CLIProxyHTTPResponse {
        let body = try JSONSerialization.data(withJSONObject: json)
        return try await authorized(method, path, query: query, body: body, headers: ["Content-Type": "application/json"])
    }

    private func authorized(_ method: String, _ path: String, query: [(String, String)] = [],
                            body: Data? = nil, headers extra: [String: String] = [:]) async throws -> CLIProxyHTTPResponse {
        guard let stored = try secrets.managementKey(for: endpoint) else { throw CLIProxyError.missingKey }
        let key = try CLIProxyManagementKey.validated(stored)
        let digest = Data(SHA256.hash(data: Data(key.utf8)))
        if let rejected = rejectedKeyDigest, rejected == digest {
            throw lockedMessage.map(CLIProxyError.locked) ?? CLIProxyError.unauthorized
        }
        var headers = extra
        headers["Authorization"] = "Bearer \(key)"
        headers["Accept"] = "application/json"
        let request = CLIProxyHTTPRequest(method: method, url: endpoint.url(path, query: query), headers: headers, body: body)
        let response = try await transport.send(request)
        switch response.status {
        case 200..<300:
            return response
        case 401:
            rejectedKeyDigest = digest
            throw CLIProxyError.unauthorized
        case 403:
            let message = CLIProxyError.serverMessage(response.body)
            if message.contains("key not set") { throw CLIProxyError.managementKeyNotSet }
            if message.contains("banned") {
                rejectedKeyDigest = digest
                lockedMessage = message
                throw CLIProxyError.locked(message)
            }
            throw CLIProxyError.forbidden(message.isEmpty ? "CLIProxyAPI refused the request" : message)
        case 404:
            // Route missing (management off) has no JSON body; a missing item has `error`.
            let message = CLIProxyError.serverMessage(response.body)
            throw message.isEmpty ? CLIProxyError.managementUnavailable : CLIProxyError.notFound(message)
        case 409, 412:
            throw CLIProxyError.conflict
        default:
            throw CLIProxyError.http(response.status, CLIProxyError.serverMessage(response.body))
        }
    }

    private func object(_ data: Data) throws -> [String: Any] {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw CLIProxyError.badResponse
        }
        return json
    }

    private static func validateState(_ state: String) throws {
        guard !state.isEmpty, state.count <= 512,
              state.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || "-_.~".unicodeScalars.contains($0) })
        else { throw CLIProxyError.invalidArgument("Invalid sign-in session") }
    }

    private static func credentialName(_ account: CLIProxyAccount) throws -> String {
        let name = account.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != "*", !name.contains("/"), !name.contains("\\") else {
            throw CLIProxyError.invalidArgument("Invalid account name")
        }
        return name
    }

    private static func clean(_ text: String?) -> String? {
        guard let text else { return nil }
        let t = String(text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.map(Character.init))
            .trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : String(t.prefix(160))
    }
}
