import Foundation
import Observation

typealias AccountID = String

struct Account: Identifiable, Equatable, Sendable {
    let id: AccountID
    let sourceID: String
    let provider: ProviderID
    let label: String?

    init(sourceID: String, provider: ProviderID, key: String, label: String?) {
        id = Self.id(sourceID: sourceID, provider: provider, key: key)
        self.sourceID = sourceID
        self.provider = provider
        self.label = label
    }

    /// Hex-encoded UTF-8 keeps the source and key unambiguous in persisted tile references.
    static func id(sourceID: String, provider: ProviderID, key: String) -> AccountID {
        func hex(_ value: String) -> String {
            value.utf8.map { String(format: "%02x", $0) }.joined()
        }
        return "\(provider.rawValue)/\(hex(sourceID))/\(hex(key))"
    }

    static func localSourceID(_ provider: ProviderID) -> String { "local.\(provider.rawValue)" }
    static func localID(_ provider: ProviderID) -> AccountID {
        id(sourceID: localSourceID(provider), provider: provider, key: "default")
    }
}

enum LimitState: Sendable {
    case loading
    case loaded(ProviderLimits)
    case signedOut
    /// Keeps the last good value through a transient failure.
    case failed(String, last: ProviderLimits?)

    var limits: ProviderLimits? {
        switch self {
        case .loading, .signedOut: nil
        case .loaded(let limits): limits
        case .failed(_, let last): last
        }
    }

    init(_ result: Result<ProviderLimits, Error>, provider: ProviderID, last: ProviderLimits?) {
        switch result {
        case .success(let limits) where limits.provider == provider: self = .loaded(limits)
        case .success: self = .failed(LimitsError.badResponse.localizedDescription, last: last)
        case .failure(LimitsError.tokenExpired), .failure(LimitsError.notConnected): self = .signedOut
        case .failure(let error): self = .failed(error.localizedDescription, last: last)
        }
    }
}

struct AccountSnapshot: Sendable {
    let account: Account
    var state: LimitState
}

struct DiscoveredAccount: Sendable {
    let provider: ProviderID
    /// Stable, non-secret handle within a provider and source. Must stay the same on token rotation.
    let key: String
    var label: String? = nil
    let fetch: @Sendable () async throws -> ProviderLimits
}

struct AccountSource: Sendable {
    /// Stable source instance ID, such as a saved connection UUID prefixed with its adapter name.
    let id: String
    /// Returns the complete inventory. Throw a safe-to-display error when it cannot be checked.
    let discover: @Sendable () async throws -> [DiscoveredAccount]

    static func local(_ fetcher: any LimitsFetcher) -> AccountSource {
        AccountSource(id: Account.localSourceID(fetcher.provider)) {
            let connected = await Task.detached { fetcher.isConnected() }.value
            guard connected else { return [] }
            return [DiscoveredAccount(provider: fetcher.provider, key: "default", fetch: fetcher.fetch)]
        }
    }
}

/// One cache for all placements of an account. Discovery and reads run independently across sources.
@MainActor
@Observable
final class AccountStore {
    private(set) var snapshots: [AccountID: AccountSnapshot] = [:]
    @ObservationIgnored private let sources: [AccountSource]
    @ObservationIgnored private var discovering: Set<String> = []
    @ObservationIgnored private var attemptedAt: [String: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var inFlight: [AccountID: UUID] = [:]

    init(sources: [AccountSource]) {
        var ids: Set<String> = []
        self.sources = sources.filter { !$0.id.isEmpty && ids.insert($0.id).inserted }
    }

    /// Refreshes every source, or only those in `sourceIDs`.
    func refresh(staleAfter: Duration = .zero, sourceIDs: Set<String>? = nil,
                 onChange: @escaping @MainActor @Sendable () -> Void = {}) async {
        await withTaskGroup(of: Void.self) { group in
            for source in sources {
                guard sourceIDs?.contains(source.id) ?? true,
                      !discovering.contains(source.id),
                      attemptedAt[source.id].map({ $0.duration(to: .now) >= staleAfter }) ?? true
                else { continue }
                discovering.insert(source.id)
                attemptedAt[source.id] = .now
                group.addTask { [self] in
                    await refresh(source, onChange: onChange)
                }
            }
        }
    }

    private func refresh(_ source: AccountSource, onChange: @MainActor @Sendable () -> Void) async {
        let discovered: [DiscoveredAccount]
        do {
            discovered = try await source.discover()
        } catch {
            discovering.remove(source.id)
            let ids = snapshots.keys.filter { snapshots[$0]?.account.sourceID == source.id && inFlight[$0] == nil }
            for id in ids {
                guard let last = snapshots[id] else { continue }
                snapshots[id]?.state = LimitState(.failure(error), provider: last.account.provider, last: last.state.limits)
            }
            if !ids.isEmpty { onChange() }
            return
        }
        discovering.remove(source.id)

        var ids: Set<AccountID> = []
        var reads: [(AccountID, UUID, DiscoveredAccount)] = []
        var changed = false
        for item in discovered where !item.key.isEmpty {
            let account = Account(sourceID: source.id, provider: item.provider, key: item.key, label: item.label)
            guard ids.insert(account.id).inserted else { continue }
            if snapshots[account.id]?.account != account {
                snapshots[account.id] = AccountSnapshot(account: account, state: snapshots[account.id]?.state ?? .loading)
                changed = true
            }
            guard inFlight[account.id] == nil else { continue }
            let attempt = UUID()
            inFlight[account.id] = attempt
            reads.append((account.id, attempt, item))
        }
        for (id, snapshot) in snapshots where snapshot.account.sourceID == source.id && !ids.contains(id) {
            snapshots.removeValue(forKey: id)
            inFlight.removeValue(forKey: id)
            changed = true
        }
        if changed { onChange() }

        await withTaskGroup(of: (AccountID, UUID, Result<ProviderLimits, Error>).self) { group in
            for (id, attempt, item) in reads {
                group.addTask {
                    do { return (id, attempt, .success(try await item.fetch())) }
                    catch { return (id, attempt, .failure(error)) }
                }
            }
            for await (id, attempt, result) in group {
                guard inFlight[id] == attempt, let snapshot = snapshots[id] else { continue }
                inFlight.removeValue(forKey: id)
                snapshots[id]?.state = LimitState(result, provider: snapshot.account.provider, last: snapshot.state.limits)
                onChange()
            }
        }
    }
}
