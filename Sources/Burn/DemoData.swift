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

    /// A made-up 2026 for Wrapped, the same on every run.
    static func wrapped(calendar: Calendar = .wrapped) -> WrappedReport {
        let year = 2026
        var random = Steady(state: 7)
        var records: [WrappedRecord] = []
        let first = calendar.date(from: DateComponents(year: year, month: 3, day: 9)) ?? .now
        let models: [(ProviderID, String, Double)] = [
            (.claude, "claude-opus-5-5", 0.5), (.claude, "claude-sonnet-5-5", 0.66), (.codex, "gpt-6-astra", 0.88),
            (.cursor, "composer-2.5", 0.95), (.antigravity, "gemini-4-neon", 1),
        ]
        func add(_ date: Date, session: String, size: Double, favorite: Int = 0) {
            let pick = random.next()
            // Most of a day goes to its favorite model.
            let (tool, model, _) = pick < 0.55 ? models[favorite] : models.first { pick <= $0.2 } ?? models[0]
            let written = Int64(3000 * size), read = Int64(520_000 * size)
            let cost = 0.42 * size * (tool == .claude ? 1.5 : 1)
            records.append(WrappedRecord(date: date, provider: tool, model: model, session: session, cost: cost, read: read,
                                         cached: read / 100 * 94, written: written, uncachedCost: cost * 7.2))
        }
        for day in 0..<288 {
            guard let start = calendar.date(byAdding: .day, value: day, to: first) else { continue }
            let streak = (170...207).contains(day)
            if !streak, random.next() < (calendar.isDateInWeekend(start) ? 0.62 : 0.2) { continue }
            let growth = 0.4 + Double(day) / 180
            let mood = random.next()
            let favorite = mood < 0.56 ? 0 : mood < 0.78 ? 2 : mood < 0.9 ? 1 : mood < 0.96 ? 4 : 3
            for i in 0..<Int(22 + 40 * random.next() * growth) {
                // Most of the day around 3 PM, with a second wind before midnight.
                let hour = random.next() < 0.75 ? 9 + 11 * (random.next() + random.next()) / 2 : 20 + 4 * random.next()
                add(start + hour * 3600, session: "\(day)-\(i / 6)", size: growth * (0.5 + random.next()), favorite: favorite)
            }
        }
        // One long evening with a lot going on at once.
        if let night = calendar.date(from: DateComponents(year: year, month: 11, day: 18, hour: 15)) {
            for minute in stride(from: 0, to: 9 * 60 + 25, by: 3) { add(night + Double(minute) * 60, session: "run", size: 1.1) }
            for agent in 0..<17 {
                let from = 190 + Int(26 * random.next()), to = 222 + Int(24 * random.next())
                for minute in stride(from: from, to: to, by: 4) { add(night + Double(minute) * 60, session: "agent-\(agent)", size: 0.7) }
                add(night + 220 * 60 + Double(agent), session: "agent-\(agent)", size: 1)
            }
        }
        return WrappedReport(year: year, records: records, calendar: calendar)
    }

    /// The same numbers on every run (SplitMix64).
    private struct Steady {
        var state: UInt64
        mutating func next() -> Double {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
        }
    }
}
