import Foundation

/// Provider of a proxy credential. Burn reads limits and models for the three it knows; any other
/// provider the proxy hosts is kept as `.other` so listings stay complete.
enum CLIProxyProvider: Hashable, Sendable {
    case claude, codex, antigravity
    case other(String)

    init(_ raw: String) {
        switch raw.trimmingCharacters(in: .whitespaces).lowercased() {
        case "claude", "anthropic": self = .claude
        case "codex", "openai": self = .codex
        case "antigravity": self = .antigravity
        case let other: self = .other(other)
        }
    }

    /// Provider id in CLIProxyAPI's API (`provider=` for OAuth, `<channel>` for model definitions).
    var apiName: String {
        switch self {
        case .claude: "claude"
        case .codex: "codex"
        case .antigravity: "antigravity"
        case .other(let raw): raw
        }
    }
}

/// Proof that a write is a direct result of something the user did (a click, a confirmed
/// dialog). Writes require one, and it can only be made on the main actor, so background refresh
/// code cannot change the proxy by accident.
struct CLIProxyUserAction: Sendable {
    let reason: String

    @MainActor init(_ reason: String) { self.reason = reason }
}

/// What `probe` learns without a key, from the proxy's public `/healthz` and `/` routes.
struct CLIProxyProbe: Equatable, Sendable {
    let endpoint: CLIProxyEndpoint
}

/// From `GET /v8/management/server/server-id` and its `X-CPA-*` headers.
struct CLIProxyServerInfo: Equatable, Sendable {
    let serverID: String?
    let version: String?
    let commit: String?
    let buildDate: String?
}

/// One credential ("auth file") in the proxy. Only non-secret fields are kept: tokens never
/// appear in this API, and the file path and raw JSON are dropped.
struct CLIProxyAccount: Identifiable, Equatable, Sendable {
    /// Stable file name, e.g. `codex-user@example.com-pro.json`. Used for writes.
    let name: String
    /// Runtime index, used by quota reads, cooldown reset and affinity release.
    let authIndex: String
    let authID: String
    let provider: CLIProxyProvider
    let label: String?
    let email: String?
    let accountType: String?
    /// `active`, `error`, `disabled`, `pending`, `refreshing`, `unknown`.
    let status: String
    let statusMessage: String?
    let disabled: Bool
    let unavailable: Bool
    let requiresSignIn: Bool
    let quotaBlocked: Bool
    let nextRetryAfter: Date?
    let lastRefresh: Date?
    /// Codex plan from the ID token claims (`plus`, `pro`, ...).
    let codexPlan: String?
    /// Codex workspace id, sent as `ChatGPT-Account-Id` on quota reads. Not a secret.
    let chatGPTAccountID: String?
    /// Claude plan metadata from the proxy (`organization_type`, `rate_limit_tier`).
    let claudeOrganizationType: String?
    let claudeRateLimitTier: String?
    /// Google Cloud project for Antigravity quota reads.
    let projectID: String?
    let priority: Int?
    let weight: Int?
    /// Passive quota headers the proxy saw on the last upstream response (Claude, Codex).
    let quotaSignals: [String: String]
    let quotaObservedAt: Date?

    var id: String { authIndex.isEmpty ? name : authIndex }

    init?(json: [String: Any]) {
        guard let name = Self.string(json["name"]) ?? Self.string(json["id"]) else { return nil }
        self.name = name
        authIndex = Self.string(json["auth_index"]) ?? ""
        authID = Self.string(json["id"]) ?? name
        provider = CLIProxyProvider(Self.string(json["provider"]) ?? Self.string(json["type"]) ?? "")
        label = Self.string(json["label"])
        email = Self.string(json["email"])
        accountType = Self.string(json["account_type"])
        status = Self.string(json["status"]) ?? "unknown"
        statusMessage = Self.string(json["status_message"])
        disabled = json["disabled"] as? Bool ?? false
        unavailable = json["unavailable"] as? Bool ?? false
        requiresSignIn = json["requires_sign_in"] as? Bool ?? false
        quotaBlocked = json["quota_blocked"] as? Bool ?? false
        nextRetryAfter = Self.date(json["next_retry_after"])
        lastRefresh = Self.date(json["last_refresh"])
        let claims = json["id_token"] as? [String: Any]
        codexPlan = Self.string(claims?["plan_type"])
        chatGPTAccountID = Self.string(claims?["chatgpt_account_id"])
        claudeOrganizationType = Self.string(json["organization_type"])
        claudeRateLimitTier = Self.string(json["rate_limit_tier"])
        projectID = Self.string(json["project_id"])
        priority = jsonDouble(json["priority"]).map { Int($0) }
        weight = jsonDouble(json["weight"]).map { Int($0) }
        let quota = json["quota"] as? [String: Any]
        var signals: [String: String] = [:]
        for (key, value) in quota?["signals"] as? [String: Any] ?? [:] {
            if let v = value as? String { signals[key.lowercased()] = v }
        }
        quotaSignals = signals
        quotaObservedAt = Self.date(quota?["observed_at"])
    }

    private static func string(_ value: Any?) -> String? {
        guard let s = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        return s
    }

    private static func date(_ value: Any?) -> Date? {
        (value as? String).flatMap(CLIProxyDate.parse)
    }
}

/// A model a credential can serve, from `GET /v8/management/credentials/models` or the
/// provider catalog in `GET /v8/management/routing/model-definitions/<channel>`.
struct CLIProxyModel: Identifiable, Equatable, Sendable {
    let id: String
    let displayName: String?
    let ownedBy: String?

    init?(json: [String: Any]) {
        guard let id = json["id"] as? String, !id.isEmpty else { return nil }
        self.id = id
        displayName = (json["display_name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        ownedBy = (json["owned_by"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// Limits of one proxy account, in the same shape Burn uses for its own providers.
struct CLIProxyQuota: Equatable, Sendable {
    enum Source: Equatable, Sendable {
        /// Read now from the provider through the proxy (`requests/api-call`).
        case live
        /// Rate-limit headers the proxy saw on its last request with this account.
        case observed
    }

    let plan: String?
    let windows: [LimitWindow]
    let source: Source
    let fetchedAt: Date
}

enum CLIProxyLoginStatus: Equatable, Sendable {
    /// The user has not finished in the browser yet, or the proxy is saving the credential.
    case waiting
    case completed(authID: String?)
    case failed(String)
}

struct CLIProxyLoginSession: Equatable, Sendable {
    let provider: CLIProxyProvider
    /// The provider's sign-in page, already checked against its expected host.
    let url: URL
    /// Opaque session id for status polling and cancel.
    let state: String
}

enum CLIProxyRoutingStrategy: String, CaseIterable, Sendable {
    case roundRobin = "round-robin"
    case weightedRoundRobin = "weighted-round-robin"
    case fillFirst = "fill-first"

    /// Mirrors the proxy's `normalizeRoutingStrategy`, aliases included.
    init?(normalizing raw: String) {
        switch raw.trimmingCharacters(in: .whitespaces).lowercased() {
        case "", "round-robin", "roundrobin", "rr": self = .roundRobin
        case "weighted-round-robin", "weightedroundrobin", "wrr": self = .weightedRoundRobin
        case "fill-first", "fillfirst", "ff": self = .fillFirst
        default: return nil
        }
    }
}

/// The `routing` section of the proxy config.
struct CLIProxyRouting: Equatable, Sendable {
    /// Nil when the config holds a value this client does not know.
    let strategy: CLIProxyRoutingStrategy?
    let sessionAffinity: Bool
    /// Go duration, e.g. `1h`. Nil means the proxy default (1h).
    let sessionAffinityTTL: String?
    /// Strong ETag of the config file this was read from. Pass it back on writes so a change made
    /// meanwhile (by the user in an editor, or another tool) is not overwritten.
    let etag: String?
}

struct CLIProxyAffinityRelease: Equatable, Sendable {
    let removed: Int
    /// False when session affinity is off in the proxy (nothing to release).
    let active: Bool
}
