import Foundation
import SwiftUI

/// Made-up accounts and spend for `Burn --preview --demo`, so screenshots of the panel and of
/// Theme Studio show realistic numbers without anyone's real usage.
enum DemoData {
    static func make(now: Date = .now) -> (limits: [ProviderLimits], usage: UsageSummary) {
        let hour: TimeInterval = 3600
        let limits = [
            ProviderLimits(provider: .claude, plan: "Max 5x", windows: [
                LimitWindow(id: "5h", label: "5h", percent: 38, resetsAt: now + 2.4 * hour),
                LimitWindow(id: "week", label: "Week", percent: 61, resetsAt: now + 3 * 24 * hour),
            ], fetchedAt: now),
            ProviderLimits(provider: .codex, plan: "Pro", windows: [
                LimitWindow(id: "5h", label: "5h", percent: 12, resetsAt: now + 4.1 * hour),
                LimitWindow(id: "week", label: "Week", percent: 44, resetsAt: now + 5 * 24 * hour),
            ], fetchedAt: now),
            ProviderLimits(provider: .cursor, plan: "Pro", windows: [
                LimitWindow(id: "month", label: "Month", percent: 83, resetsAt: now + 11 * 24 * hour),
            ], fetchedAt: now),
        ]
        let day: TimeInterval = 24 * hour
        let start = Calendar.current.startOfDay(for: now) - 29 * day
        let buckets = (0..<30).map { i -> UsageBucket in
            // A steady week rhythm with a busier middle, the same on every run.
            let base = 6 + 4 * sin(Double(i) / 2.2) + Double(i % 7 < 5 ? 5 : 1)
            return UsageBucket(start: start + Double(i) * day,
                               cost: [.claude: base * 1.6, .codex: base * 0.7, .cursor: base * 0.25])
        }
        let byProvider = buckets.reduce(into: [ProviderID: Double]()) { sums, bucket in
            for (p, cost) in bucket.cost { sums[p, default: 0] += cost }
        }
        let usage = UsageSummary(period: .all, cost: byProvider.values.reduce(0, +), tokens: 412_800_000,
                                 byProvider: byProvider, buckets: buckets, unit: .day)
        return (limits, usage)
    }
}
