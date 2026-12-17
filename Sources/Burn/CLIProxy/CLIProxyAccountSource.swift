import Foundation

/// Maps proxy credentials onto Burn's accounts. Only Claude, Codex and Antigravity are shown;
/// other providers the proxy hosts stay out of the panel.
enum CLIProxyAccounts {
    /// One source for the proxy Burn is connected to. Its accounts are keyed by `auth_index`,
    /// which survives token refreshes and never carries the email.
    static let sourceID = "cliproxy"

    static func provider(_ provider: CLIProxyProvider) -> ProviderID? {
        switch provider {
        case .claude: .claude
        case .codex: .codex
        case .antigravity: .antigravity
        case .other: nil
        }
    }

    static func key(_ account: CLIProxyAccount) -> String { account.id }

    static func label(_ account: CLIProxyAccount) -> String? { account.label ?? account.email }

    static func accountID(_ account: CLIProxyAccount) -> AccountID? {
        provider(account.provider).map { Account.id(sourceID: sourceID, provider: $0, key: key(account)) }
    }

    static func limits(_ quota: CLIProxyQuota, provider: ProviderID) -> ProviderLimits {
        ProviderLimits(provider: provider, plan: quota.plan, windows: quota.windows, fetchedAt: quota.fetchedAt)
    }

    /// Account states the proxy reports, as the errors the account cache understands.
    static func blocked(_ account: CLIProxyAccount) -> Error? {
        if account.requiresSignIn { return LimitsError.tokenExpired }
        if account.disabled { return CLIProxyAccountError.disabled }
        return nil
    }

    static func discovered(_ accounts: [CLIProxyAccount],
                           read: @escaping @Sendable (CLIProxyAccount) async throws -> CLIProxyQuota) -> [DiscoveredAccount] {
        accounts.compactMap { account in
            guard let provider = provider(account.provider) else { return nil }
            return DiscoveredAccount(provider: provider, key: key(account), label: label(account)) {
                if let error = blocked(account) { throw error }
                do {
                    return limits(try await read(account), provider: provider)
                } catch CLIProxyError.accountUnauthorized {
                    throw LimitsError.tokenExpired
                }
            }
        }
    }
}

enum CLIProxyAccountError: LocalizedError, Equatable {
    case disabled

    var errorDescription: String? {
        switch self {
        case .disabled: "Turned off in CLIProxyAPI"
        }
    }
}

/// Keeps live quota reads (which cost the proxy an upstream request) to a slow cadence. Between
/// reads the last live value stands, or the proxy's observed headers when they are newer.
actor CLIProxyQuotaCache {
    private let interval: TimeInterval
    private let now: @Sendable () -> Date
    private var live: [String: CLIProxyQuota] = [:]

    init(interval: TimeInterval = 600, now: @escaping @Sendable () -> Date = { .now }) {
        self.interval = interval
        self.now = now
    }

    func quota(for account: CLIProxyAccount,
               read: @Sendable (CLIProxyAccount) async throws -> CLIProxyQuota) async throws -> CLIProxyQuota {
        let key = CLIProxyAccounts.key(account)
        if let cached = live[key], now().timeIntervalSince(cached.fetchedAt) < interval {
            if let observed = CLIProxyQuotaReader.observed(account), observed.fetchedAt > cached.fetchedAt {
                return observed
            }
            return cached
        }
        let quota = try await read(account)
        if quota.source == .live { live[key] = quota }
        return quota
    }

    /// Forgets accounts the proxy no longer lists, and everything after a key or endpoint change.
    func keep(_ keys: Set<String>?) {
        guard let keys else { live = [:]; return }
        live = live.filter { keys.contains($0.key) }
    }
}
