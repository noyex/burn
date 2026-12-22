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

    /// Synchronous; call off the main actor.
    func summary(for period: Period, now: Date = .now) throws -> UsageSummary {
        var cal = Calendar.current
        cal.firstWeekday = 2 // weeks start Monday
        cal.minimumDaysInFirstWeek = 4

        // No store yet (first launch): behave like an empty one.
        let db = FileManager.default.fileExists(atPath: path) ? try openReadOnly() : nil
        defer { sqlite3_close(db) }

        let todayStart = cal.startOfDay(for: now)
        let tomorrow = cal.date(byAdding: .day, value: 1, to: todayStart)!
        let unit: BucketUnit
        let component: Calendar.Component
        let start: Date
        // Exclusive end; buckets run until they reach it.
        let end: Date
        // Usage before this is left out, even when the first bucket starts earlier.
        var since: Date?
        switch period {
        case .today:
            // Rolling 24 hours in clock-hour buckets, so the first one is usually partial.
            let dayAgo = now.addingTimeInterval(-24 * 3600)
            since = dayAgo
            (unit, component) = (.hour, .hour)
            start = cal.dateInterval(of: .hour, for: dayAgo)?.start ?? dayAgo
            end = cal.dateInterval(of: .hour, for: now)?.end ?? now
        case .week:
            (unit, component, start, end) = (.day, .day, cal.date(byAdding: .day, value: -6, to: todayStart)!, tomorrow)
        case .month:
            (unit, component, start, end) = (.day, .day, cal.date(byAdding: .day, value: -29, to: todayStart)!, tomorrow)
        case .all:
            var first: Int64?
            try query(db, "SELECT MIN(ts_ms) FROM usage") { stmt in
                if sqlite3_column_type(stmt, 0) != SQLITE_NULL { first = sqlite3_column_int64(stmt, 0) }
            }
            let firstDate = first.map { Date(timeIntervalSince1970: Double($0) / 1000) } ?? now
            start = cal.dateInterval(of: .weekOfYear, for: min(firstDate, now))?.start ?? todayStart
            end = cal.dateInterval(of: .weekOfYear, for: now)?.end ?? tomorrow
            (unit, component) = (.week, .weekOfYear)
        }

        // Bucket start dates, contiguous.
        var starts: [Date] = []
        var cursor = start
        while cursor < end {
            starts.append(cursor)
            cursor = cal.date(byAdding: component, value: 1, to: cursor)!
        }
        let startsMs = starts.map { Int64($0.timeIntervalSince1970 * 1000) }

        var costs = [[ProviderID: Double]](repeating: [:], count: starts.count)
        var byProvider: [ProviderID: Double] = [:]
        var tokensByProvider: [ProviderID: Int64] = [:]
        var costByModel: [String: Double] = [:]
        var tokensByModel: [String: Int64] = [:]
        var tokens: Int64 = 0
        var total = 0.0
        let sql = "SELECT ts_ms, provider, cost_usd, input + cache_read + cache_write + output, model FROM usage WHERE ts_ms >= ? AND ts_ms < ?"
        try query(db, sql, binds: [Int64((since ?? start).timeIntervalSince1970 * 1000), Int64(end.timeIntervalSince1970 * 1000)]) { stmt in
            guard let c = sqlite3_column_text(stmt, 1), let p = ProviderID(rawValue: String(cString: c)) else { return }
            let ts = sqlite3_column_int64(stmt, 0)
            let cost = sqlite3_column_double(stmt, 2)
            // Last bucket whose start <= ts.
            var lo = 0, hi = startsMs.count - 1
            while lo < hi {
                let mid = (lo + hi + 1) / 2
                if startsMs[mid] <= ts { lo = mid } else { hi = mid - 1 }
            }
            costs[lo][p, default: 0] += cost
            byProvider[p, default: 0] += cost
            total += cost
            let count = sqlite3_column_int64(stmt, 3)
            let model = sqlite3_column_text(stmt, 4).map { String(cString: $0) } ?? "Unknown model"
            tokens += count
            tokensByProvider[p, default: 0] += count
            costByModel[model.isEmpty ? "Unknown model" : model, default: 0] += cost
            tokensByModel[model.isEmpty ? "Unknown model" : model, default: 0] += count
        }

        let buckets = zip(starts, costs).map { UsageBucket(start: $0, cost: $1) }
        return UsageSummary(period: period, cost: total, tokens: tokens, byProvider: byProvider, buckets: buckets, unit: unit,
                            tokensByProvider: tokensByProvider, costByModel: costByModel, tokensByModel: tokensByModel)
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
