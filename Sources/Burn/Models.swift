import Foundation

enum ProviderID: String, CaseIterable, Codable, Identifiable, Sendable {
    case claude, codex, cursor, antigravity

    var id: String { rawValue }

    var name: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .cursor: "Cursor"
        case .antigravity: "Antigravity"
        }
    }

    /// Official CLI command that signs in; Burn reads the credentials it stores.
    var loginCommand: String {
        switch self {
        case .claude: "claude auth login"
        case .codex: "codex login"
        case .cursor: "cursor-agent login"
        case .antigravity: "agy"
        }
    }
}

/// One rate-limit window of a provider, e.g. Claude's 5-hour or weekly limit.
struct LimitWindow: Identifiable, Hashable, Sendable {
    /// Stable key used to remember the user's menu bar choice, e.g. "5h", "week", "month", "total", "api".
    let id: String
    /// Short label shown in the UI, e.g. "5h", "Week", "Month", "API".
    let label: String
    /// 0...100 (may exceed 100 if the provider reports overage).
    let percent: Double
    let resetsAt: Date?
    /// A narrower cap (e.g. one model's weekly limit) shown as a small line, not a big number.
    var minor = false
}

extension LimitWindow {
    /// Share still left, 0...100.
    var left: Int { Int(min(max(100 - percent, 0), 100).rounded()) }

    /// The small windows a card lists next to `primary`. A hidden one still shows once it is used
    /// up, so the card explains why work stopped.
    static func cardSecondaries(_ windows: [LimitWindow], primary: LimitWindow, hidden: Set<String>) -> [LimitWindow] {
        windows.filter { w in
            w.id != primary.id && (!hidden.contains(w.id) || min(max(100 - w.percent, 0), 100).rounded() <= 0)
        }
    }
}

struct ProviderLimits: Sendable {
    let provider: ProviderID
    /// Human-readable plan, e.g. "Max 5x", "Pro", "Free". Nil if unknown.
    let plan: String?
    /// Ordered from shortest to longest window.
    let windows: [LimitWindow]
    let fetchedAt: Date
    /// Account-scoped activity supplied by the source, when it has that information.
    var lastUsedAt: Date? = nil
}

enum LimitsError: LocalizedError {
    case notConnected
    case tokenExpired
    case http(Int)
    case badResponse

    var errorDescription: String? {
        switch self {
        case .notConnected: "Not signed in"
        case .tokenExpired: "Session expired, open the app to sign in again"
        case .http(let code): "Request failed (\(code))"
        case .badResponse: "Unexpected response"
        }
    }
}

protocol LimitsFetcher: Sendable {
    var provider: ProviderID { get }
    /// Cheap local check (credentials present). Must not hit the network.
    func isConnected() -> Bool
    func fetch() async throws -> ProviderLimits
}

enum Period: String, CaseIterable, Identifiable, Sendable {
    /// `today` is the last 24 hours; saved layouts reference the raw value, so it keeps its name.
    case today, week, month, all

    var id: String { rawValue }

    var title: String {
        switch self {
        case .today: "24h"
        case .week: "7D"
        case .month: "30D"
        case .all: "All"
        }
    }
}

enum BucketUnit: Sendable { case hour, day, week }

struct UsageBucket: Sendable, Identifiable {
    let start: Date
    let cost: [ProviderID: Double]
    var id: Date { start }
    var total: Double { cost.values.reduce(0, +) }
}

struct UsageSummary: Sendable {
    let period: Period
    let cost: Double
    let tokens: Int64
    let byProvider: [ProviderID: Double]
    /// Contiguous buckets (zero-filled) covering the period, oldest first.
    let buckets: [UsageBucket]
    let unit: BucketUnit
    var tokensByProvider: [ProviderID: Int64] = [:]
    var costByModel: [String: Double] = [:]
    var tokensByModel: [String: Int64] = [:]
}
