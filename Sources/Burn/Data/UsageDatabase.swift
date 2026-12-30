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
        try summaries(for: [period], now: now).summaries[period]!
    }

    /// Zero-allocation provider lookup from a SQLite UTF-8 column pointer.
    private static func matchProvider(_ ptr: UnsafePointer<UInt8>, _ len: Int) -> ProviderID? {
        switch len {
        case 5 where memcmp(ptr, "codex", 5) == 0: .codex
        case 6 where memcmp(ptr, "claude", 6) == 0: .claude
        case 6 where memcmp(ptr, "cursor", 6) == 0: .cursor
        case 11 where memcmp(ptr, "antigravity", 11) == 0: .antigravity
        default: nil
        }
    }

    /// Computes one or more period summaries in a single pass on one read-only SQLite connection,
    /// avoiding temporary B-tree sorts and per-row String allocations.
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
            var cursor = 0
            var costs: [[ProviderID: Double]]
            var byProvider: [ProviderID: Double] = [:]
            var tokensByProvider: [ProviderID: Int64] = [:]
            var costByModelIdx: [Double] = []
            var tokensByModelIdx: [Int64] = []
            var tokens: Int64 = 0
            var total = 0.0

            mutating func bucketIndex(for ts: Int64) -> Int {
                // Fast monotonic path when rows arrive ordered by `usage_ts`, with binary-search fallback.
                if startsMs[cursor] <= ts {
                    if cursor + 1 < startsMs.count && startsMs[cursor + 1] <= ts {
                        if cursor + 2 < startsMs.count && startsMs[cursor + 2] <= ts {
                            var lo = cursor + 1, hi = startsMs.count - 1
                            while lo < hi {
                                let mid = (lo + hi + 1) / 2
                                if startsMs[mid] <= ts { lo = mid } else { hi = mid - 1 }
                            }
                            cursor = lo
                        } else {
                            cursor += 1
                        }
                    }
                    return cursor
                }
                var lo = 0, hi = cursor - 1
                while lo < hi {
                    let mid = (lo + hi + 1) / 2
                    if startsMs[mid] <= ts { lo = mid } else { hi = mid - 1 }
                }
                cursor = lo
                return lo
            }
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

        // Intern unique model names once per scan so 165k rows allocate ~30 Strings instead of 165k.
        var modelNames: [String] = ["Unknown model"]
        var modelBytes: [[UInt8]] = [[]]
        var modelIndexByKey: [Data: Int] = [Data(): 0]
        var lastModelIdx = 0

        func internModel(_ stmt: OpaquePointer?) -> Int {
            guard let ptr = sqlite3_column_text(stmt, 4) else { return 0 }
            let len = Int(sqlite3_column_bytes(stmt, 4))
            guard len > 0 else { return 0 }
            let last = modelBytes[lastModelIdx]
            if last.count == len && last.withUnsafeBytes({ memcmp($0.baseAddress!, ptr, len) == 0 }) {
                return lastModelIdx
            }
            let key = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: ptr), count: len, deallocator: .none)
            if let existing = modelIndexByKey[key] {
                lastModelIdx = existing
                return existing
            }
            let ownedBytes = Array(UnsafeBufferPointer(start: ptr, count: len))
            let ownedData = Data(ownedBytes)
            let name = String(decoding: ownedBytes, as: UTF8.self)
            let idx = modelNames.count
            modelNames.append(name)
            modelBytes.append(ownedBytes)
            modelIndexByKey[ownedData] = idx
            lastModelIdx = idx
            return idx
        }

        if hasUsage, let db, !plans.isEmpty {
            let minStart = plans.map { $0.startsMs[0] }.min()!
            let maxEnd = plans.map(\.endMs).max()!
            let sql = "SELECT ts_ms, provider, cost_usd, input + cache_read + cache_write + output, model FROM usage WHERE ts_ms >= ? AND ts_ms < ?"
            try query(db, sql, binds: [minStart, maxEnd]) { stmt in
                guard let provPtr = sqlite3_column_text(stmt, 1) else { return }
                let provLen = Int(sqlite3_column_bytes(stmt, 1))
                guard let p = Self.matchProvider(provPtr, provLen) else { return }
                let ts = sqlite3_column_int64(stmt, 0)
                let cost = sqlite3_column_double(stmt, 2)
                let count = sqlite3_column_int64(stmt, 3)
                let mIdx = internModel(stmt)
                for i in plans.indices {
                    guard ts >= plans[i].startsMs[0], ts < plans[i].endMs else { continue }
                    let b = plans[i].bucketIndex(for: ts)
                    plans[i].costs[b][p, default: 0] += cost
                    plans[i].byProvider[p, default: 0] += cost
                    plans[i].total += cost
                    plans[i].tokens += count
                    plans[i].tokensByProvider[p, default: 0] += count
                    if mIdx >= plans[i].costByModelIdx.count {
                        let grow = mIdx + 1 - plans[i].costByModelIdx.count
                        plans[i].costByModelIdx.append(contentsOf: repeatElement(0, count: grow))
                        plans[i].tokensByModelIdx.append(contentsOf: repeatElement(0, count: grow))
                    }
                    plans[i].costByModelIdx[mIdx] += cost
                    plans[i].tokensByModelIdx[mIdx] += count
                }
            }
        }

        var result: [Period: UsageSummary] = [:]
        result.reserveCapacity(plans.count)
        for plan in plans {
            var costByModel: [String: Double] = [:]
            var tokensByModel: [String: Int64] = [:]
            for idx in plan.costByModelIdx.indices where plan.costByModelIdx[idx] != 0 || plan.tokensByModelIdx[idx] != 0 {
                let name = modelNames[idx]
                // Different byte strings can share a display key, including the missing-model fallback.
                costByModel[name, default: 0] += plan.costByModelIdx[idx]
                tokensByModel[name, default: 0] += plan.tokensByModelIdx[idx]
            }
            let buckets = zip(plan.starts, plan.costs).map { UsageBucket(start: $0, cost: $1) }
            result[plan.period] = UsageSummary(
                period: plan.period, cost: plan.total, tokens: plan.tokens, byProvider: plan.byProvider,
                buckets: buckets, unit: plan.unit, tokensByProvider: plan.tokensByProvider,
                costByModel: costByModel, tokensByModel: tokensByModel)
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
