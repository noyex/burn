import Foundation
import SQLite3

enum UsageDatabaseError: LocalizedError {
    case open(String)
    case query(String)

    var errorDescription: String? {
        switch self {
        case .open(let m): "Can't open usage database: \(m)"
        case .query(let m): "Usage query failed: \(m)"
        }
    }
}

final class UsageDatabase: Sendable {
    let path: String

    init(path: String? = nil) {
        self.path = path ?? UsageStore.dbPath
    }

    /// True once at least one usage record has been imported.
    func hasAnyUsage() throws -> Bool {
        guard FileManager.default.fileExists(atPath: path) else { return false }
        let db = try openReadOnly()
        defer { sqlite3_close(db) }
        var found = false
        do { try query(db, "SELECT 1 FROM usage LIMIT 1") { _ in found = true } }
        catch UsageDatabaseError.query(let m) where m.contains("no such table") { return false }
        return found
    }

    private func openReadOnly() throws -> OpaquePointer? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            let m = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            sqlite3_close(db)
            throw UsageDatabaseError.open(m)
        }
        sqlite3_busy_timeout(db, 3000)
        return db
    }

    private static let providerFilter = ProviderID.allCases.map { "'\($0.rawValue)'" }.joined(separator: ", ")

    /// Synchronous; call off the main actor.
    func summary(for period: Period, now: Date = .now) throws -> UsageSummary {
        try summaries(for: [period], now: now).summaries[period]!
    }

    /// Computes one or more period summaries on a single read-only SQLite connection using SQL aggregation
    /// over 15-minute slots (preserves DST and non-hour timezone boundaries while cutting row traffic ~100x).
    func summaries(for periods: [Period], now: Date = .now) throws -> (summaries: [Period: UsageSummary], hasUsage: Bool) {
        var cal = Calendar.current
        cal.firstWeekday = 2 // weeks start Monday
        cal.minimumDaysInFirstWeek = 4

        // No store yet (first launch): behave like an empty one.
        let db = FileManager.default.fileExists(atPath: path) ? try openReadOnly() : nil
        defer { sqlite3_close(db) }

        var firstMs: Int64?
        if let db {
            do {
                try query(db, "SELECT MIN(ts_ms) FROM usage") { stmt in
                    if sqlite3_column_type(stmt, 0) != SQLITE_NULL { firstMs = sqlite3_column_int64(stmt, 0) }
                }
            } catch UsageDatabaseError.query(let m) where m.contains("no such table") {
                firstMs = nil
            }
        }
        let hasUsage = firstMs != nil

        let todayStart = cal.startOfDay(for: now)
        let tomorrow = cal.date(byAdding: .day, value: 1, to: todayStart)!

        struct Plan {
            let period: Period
            let unit: BucketUnit
            let starts: [Date]
            let startsMs: [Int64]
            let endMs: Int64
            var costs: [[ProviderID: Double]]
            var byProvider: [ProviderID: Double] = [:]
            var tokensByProvider: [ProviderID: Int64] = [:]
            var costByModel: [String: Double] = [:]
            var tokensByModel: [String: Int64] = [:]
            var tokens: Int64 = 0
            var total = 0.0
        }

        var plans: [Plan] = periods.map { period in
            let unit: BucketUnit
            let component: Calendar.Component
            let start: Date
            let end: Date
            switch period {
            case .today:
                (unit, component, start, end) = (.hour, .hour, todayStart, tomorrow)
            case .week:
                (unit, component, start, end) = (.day, .day, cal.date(byAdding: .day, value: -6, to: todayStart)!, tomorrow)
            case .month:
                (unit, component, start, end) = (.day, .day, cal.date(byAdding: .day, value: -29, to: todayStart)!, tomorrow)
            case .all:
                let firstDate = firstMs.map { Date(timeIntervalSince1970: Double($0) / 1000) } ?? now
                start = cal.dateInterval(of: .weekOfYear, for: min(firstDate, now))?.start ?? todayStart
                end = cal.dateInterval(of: .weekOfYear, for: now)?.end ?? tomorrow
                (unit, component) = (.week, .weekOfYear)
            }
            var starts: [Date] = []
            var cursor = start
            while cursor < end {
                starts.append(cursor)
                cursor = cal.date(byAdding: component, value: 1, to: cursor)!
            }
            let startsMs = starts.map { Int64($0.timeIntervalSince1970 * 1000) }
            return Plan(period: period, unit: unit, starts: starts, startsMs: startsMs,
                        endMs: Int64(end.timeIntervalSince1970 * 1000),
                        costs: [[ProviderID: Double]](repeating: [:], count: starts.count))
        }

        if hasUsage, let db, !plans.isEmpty {
            let minStart = plans.map { $0.startsMs[0] }.min()!
            let maxEnd = plans.map(\.endMs).max()!
            // 15-minute slots align with every IANA timezone offset and DST transition.
            let slotSql = """
            SELECT CASE WHEN ts_ms >= 0 THEN (ts_ms / 900000) * 900000
                        ELSE ((ts_ms - 899999) / 900000) * 900000 END AS slot,
                   provider, SUM(cost_usd), SUM(input + cache_read + cache_write + output)
            FROM usage
            WHERE ts_ms >= ? AND ts_ms < ?
            GROUP BY slot, provider
            """
            try query(db, slotSql, binds: [minStart, maxEnd]) { stmt in
                guard let c = sqlite3_column_text(stmt, 1), let p = ProviderID(rawValue: String(cString: c)) else { return }
                let slot = sqlite3_column_int64(stmt, 0)
                let cost = sqlite3_column_double(stmt, 2)
                let count = sqlite3_column_int64(stmt, 3)
                for idx in plans.indices {
                    let startsMs = plans[idx].startsMs
                    guard slot >= startsMs[0], slot < plans[idx].endMs else { continue }
                    var lo = 0, hi = startsMs.count - 1
                    while lo < hi {
                        let mid = (lo + hi + 1) / 2
                        if startsMs[mid] <= slot { lo = mid } else { hi = mid - 1 }
                    }
                    plans[idx].costs[lo][p, default: 0] += cost
                    plans[idx].byProvider[p, default: 0] += cost
                    plans[idx].total += cost
                    plans[idx].tokens += count
                    plans[idx].tokensByProvider[p, default: 0] += count
                }
            }

            let modelSql = """
            SELECT COALESCE(NULLIF(model, ''), 'Unknown model'),
                   SUM(cost_usd), SUM(input + cache_read + cache_write + output)
            FROM usage
            WHERE ts_ms >= ? AND ts_ms < ? AND provider IN (\(Self.providerFilter))
            GROUP BY 1
            """
            for idx in plans.indices {
                try query(db, modelSql, binds: [plans[idx].startsMs[0], plans[idx].endMs]) { stmt in
                    let model = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? "Unknown model"
                    plans[idx].costByModel[model, default: 0] += sqlite3_column_double(stmt, 1)
                    plans[idx].tokensByModel[model, default: 0] += sqlite3_column_int64(stmt, 2)
                }
            }
        }

        var result: [Period: UsageSummary] = [:]
        result.reserveCapacity(plans.count)
        for plan in plans {
            let buckets = zip(plan.starts, plan.costs).map { UsageBucket(start: $0, cost: $1) }
            result[plan.period] = UsageSummary(
                period: plan.period, cost: plan.total, tokens: plan.tokens, byProvider: plan.byProvider,
                buckets: buckets, unit: plan.unit, tokensByProvider: plan.tokensByProvider,
                costByModel: plan.costByModel, tokensByModel: plan.tokensByModel)
        }
        return (result, hasUsage)
    }

    private func query(_ db: OpaquePointer?, _ sql: String, binds: [Int64] = [], row: (OpaquePointer?) -> Void) throws {
        guard db != nil else { return }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw UsageDatabaseError.query(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        for (i, v) in binds.enumerated() { sqlite3_bind_int64(stmt, Int32(i + 1), v) }
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW { row(stmt) }
            else if rc == SQLITE_DONE { return }
            else { throw UsageDatabaseError.query(String(cString: sqlite3_errmsg(db))) }
        }
    }
}
