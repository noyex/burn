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

/// Keeps live quota reads (each costs the proxy an upstream request) to a slow cadence, for one
/// connection at a time. Failures are kept too, so a rejected account or a failing provider is
/// not asked again on every refresh, and a failure surfaces instead of an older value passing
/// for a current one.
///
/// The proxy's observed headers stand in only while they are recent and newer than what Burn
/// read itself. A rejected token beats every observation made before it.
actor CLIProxyQuotaCache {
    private struct Live {
        let quota: CLIProxyQuota
        let at: Date
    }

    private struct Failure {
        let error: CLIProxyError
        let at: Date
    }

    private let interval: TimeInterval
    private let retryInterval: TimeInterval
    private let now: @Sendable () -> Date
    private var live: [String: Live] = [:]
    private var failures: [String: Failure] = [:]
    private var connection = 0

    init(interval: TimeInterval = 600, retryInterval: TimeInterval = 60,
         now: @escaping @Sendable () -> Date = { .now }) {
        self.interval = interval
        self.retryInterval = retryInterval
        self.now = now
    }

    func quota(for account: CLIProxyAccount, connection: Int? = nil,
               read: @Sendable (CLIProxyAccount) async throws -> CLIProxyQuota) async throws -> CLIProxyQuota {
        let started = connection ?? self.connection
        // A newer connection may arrive before its reset does; an older one is over.
        if started > self.connection { reset(connection: started) }
        guard started == self.connection else { throw CancellationError() }
        let key = CLIProxyAccounts.key(account)
        let time = now()
        let observed = CLIProxyQuotaReader.observed(account).flatMap {
            time.timeIntervalSince($0.fetchedAt) < interval ? $0 : nil
        }
        if let failure = failures[key], time.timeIntervalSince(failure.at) < wait(after: failure.error) {
            if let fallback = fallback(observed, after: failure, key: key) { return fallback }
            throw failure.error
        }
        if let cached = live[key], time.timeIntervalSince(cached.at) < interval {
            if let observed, observed.fetchedAt > cached.quota.fetchedAt { return observed }
            return cached.quota
        }
        do {
            let quota = try await read(account)
            guard started == self.connection else { throw CancellationError() }
            failures[key] = nil
            if quota.source == .live { live[key] = Live(quota: quota, at: now()) }
            return quota
        } catch let error as CLIProxyError {
            guard started == self.connection else { throw CancellationError() }
            switch error {
            case .unauthorized, .locked, .missingKey, .invalidKey:
                // The management key's problem, not the account's. The controller handles it.
                throw error
            default:
                break
            }
            let failure = Failure(error: error, at: now())
            failures[key] = failure
            if error == .accountUnauthorized { live[key] = nil }
            if let fallback = fallback(observed, after: failure, key: key) { return fallback }
            throw error
        }
    }

    private func wait(after error: CLIProxyError) -> TimeInterval {
        error == .accountUnauthorized ? interval : retryInterval
    }

    private func fallback(_ observed: CLIProxyQuota?, after failure: Failure, key: String) -> CLIProxyQuota? {
        guard let observed else { return nil }
        if failure.error == .accountUnauthorized { return observed.fetchedAt > failure.at ? observed : nil }
        return observed.fetchedAt > (live[key]?.quota.fetchedAt ?? .distantPast) ? observed : nil
    }

    /// Forgets accounts the proxy no longer lists.
    func keep(_ keys: Set<String>) {
        live = live.filter { keys.contains($0.key) }
        failures = failures.filter { keys.contains($0.key) }
    }

    /// Starts over for a new endpoint or key; reads still running for the old one are dropped.
    func reset(connection: Int) {
        self.connection = max(self.connection, connection)
        live = [:]
        failures = [:]
    }

    /// After a sign-in, an account rejected before is read again right away.
    func forgetFailures() {
        failures = [:]
    }
}
