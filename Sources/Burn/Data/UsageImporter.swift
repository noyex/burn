import CryptoKit
import Foundation
import SQLite3

struct ImportProgress: Sendable {
    let done: Int
    let total: Int
}

struct ImportOutcome: Sendable {
    let parsedFiles: Int
    let newRows: Int
    let totalRows: Int
    /// True whenever at least one row was inserted, updated or deleted in `usage`.
    let changed: Bool
}

/// Imports Claude Code / Codex usage from local session logs (and T3 Code's caches) into Burn's own store.
actor UsageImporter {
    static let shared = UsageImporter()

    private struct Job: Sendable {
        let path: String
        let size: Int64
        let mtime: Double
        let kind: Kind
        enum Kind: Sendable { case claude, codex, antigravity }
    }

    private struct Parsed: Sendable {
        let job: Job
        let rows: [UsageRow]?
    }

    private static let columns = UsageStore.columns.joined(separator: ",")
    private static let placeholders = UsageStore.columns.map { _ in "?" }.joined(separator: ",")
    /// A row replaces an existing one with the same id only if it ranks better: log before T3 cache, then the
    /// earliest timestamp, then the lowest source path; a re-import of the same source always overwrites.
    /// Keeps T3's "first occurrence wins" deterministic whatever order files finish parsing in.
    private static let upsert = "INSERT INTO usage (\(columns)) VALUES (\(placeholders)) ON CONFLICT(id) DO UPDATE SET "
        + UsageStore.columns.dropFirst().map { "\($0)=excluded.\($0)" }.joined(separator: ",")
        + " WHERE (" + UsageStore.columns.dropFirst().map { "excluded.\($0) IS NOT usage.\($0)" }.joined(separator: " OR ") + ")"
        + " AND (excluded.origin < usage.origin OR (excluded.origin = usage.origin AND (excluded.source = usage.source"
        + " OR excluded.ts_ms < usage.ts_ms OR (excluded.ts_ms = usage.ts_ms AND excluded.source < usage.source))))"
    private static var concurrency: Int { min(4, max(2, ProcessInfo.processInfo.activeProcessorCount / 2)) }
    private var activeRates: ModelRates?
    /// Stat-only rate stamp captured immediately BEFORE `activeRates` was loaded, so mid-run file changes
    /// are never accidentally recorded under the old rate table.
    private var activeRatesStamp: String?

    private func getRates() async -> ModelRates {
        if let activeRates { return activeRates }
        let preStamp = ModelRates.sourceStamp()
        let loaded = await ModelRates.load()
        activeRates = loaded
        activeRatesStamp = preStamp
        return loaded
    }

    func run(countRows: Bool = false, progress: @escaping @Sendable (ImportProgress) -> Void) async throws -> ImportOutcome {
        defer {
            activeRates = nil
            activeRatesStamp = nil
            ModelRates.clearCache()
        }
        try FileManager.default.createDirectory(atPath: (UsageStore.dbPath as NSString).deletingLastPathComponent,
                                                withIntermediateDirectories: true)
        let conn = try SQLiteConnection(path: UsageStore.dbPath)
        _ = try conn.scalarText("PRAGMA journal_mode=WAL")
        try conn.exec("PRAGMA synchronous=NORMAL")
        guard try Self.migrate(conn) else {
            let existing = countRows ? try conn.scalarInt("SELECT count(*) FROM usage") : 0
            return ImportOutcome(parsedFiles: 0, newRows: 0, totalRows: existing, changed: false)
        }
        let before = countRows ? try conn.scalarInt("SELECT count(*) FROM usage") : 0
        var usageChanges = 0

        let known = try knownFiles(conn)
        let home = NSHomeDirectory()
        // CLIProxy profiles keep separate transcripts. Use the same row IDs as the default profiles.
        let all = Self.discover(home + "/.claude/projects", kind: .claude)
            + Self.discover(home + "/.claude-proxy/projects", kind: .claude)
            + Self.discover(home + "/.codex/sessions", kind: .codex)
            + Self.discover(home + "/.codex-proxy/sessions", kind: .codex)
            + Self.discover(home + "/.codex-proxy/archived_sessions", kind: .codex)
            + Self.discoverAntigravity(home: home)
        let jobs = all.filter { j in known[j.path].map { $0 != (j.size, j.mtime) } ?? true }
        let caches = Self.t3Caches(in: home + "/.t3/userdata")
        let cursorCache = Self.t3CursorCache(in: home + "/.t3/userdata")
        let total = jobs.count + caches.count + (cursorCache == nil ? 0 : 1)
        var done = 0
        progress(ImportProgress(done: 0, total: total))

        let upsertStmt = try conn.prepare(Self.upsert)
        let fileStmt = try conn.prepare("INSERT OR REPLACE INTO files VALUES (?,?,?)")
        let existingIdsStmt = try conn.prepare("SELECT id FROM usage WHERE source = ? AND origin = 'log'")
        let deleteRowStmt = try conn.prepare("DELETE FROM usage WHERE id = ? AND source = ? AND origin = 'log'")
        let deleteFileStmt = try conn.prepare("DELETE FROM files WHERE path = ?")
        defer {
            sqlite3_finalize(upsertStmt)
            sqlite3_finalize(fileStmt)
            sqlite3_finalize(existingIdsStmt)
            sqlite3_finalize(deleteRowStmt)
            sqlite3_finalize(deleteFileStmt)
        }
        let batch = Batch(conn)

        // Logs: parsed concurrently, written serially using diff-based updates so appending to a large transcript
        // only inserts new rows instead of deleting and re-indexing the entire file history.
        var parsedFiles = 0
        var unreadableLogs = Set<String>()
        do {
            if !jobs.isEmpty {
                let rates = await getRates()
                try await withThrowingTaskGroup(of: Parsed.self) { group in
                    var iterator = jobs.makeIterator()
                    func spawn() {
                        guard let job = iterator.next() else { return }
                        group.addTask {
                            let records: [UsageRecord]? = switch job.kind {
                            case .claude: try? parseClaudeRecords(path: job.path)
                            case .codex: try? parseCodexRecords(path: job.path)
                            case .antigravity: try? AntigravityUsage.parseDatabase(path: job.path)
                            }
                            let project = job.kind == .claude ? URL(fileURLWithPath: job.path).deletingLastPathComponent().lastPathComponent : nil
                            return Parsed(job: job, rows: records.map { makeRows($0, path: job.path, origin: "log", project: project, rates: rates) })
                        }
                    }
                    for _ in 0..<Self.concurrency { spawn() }
                    while let r = try await group.next() {
                        spawn()
                        done += 1
                        if let rows = r.rows {
                            try batch.open()
                            let changesBefore = conn.totalChanges
                            var existingIds = Set<String>()
                            bindText(existingIdsStmt, 1, r.job.path)
                            while sqlite3_step(existingIdsStmt) == SQLITE_ROW {
                                if let c = sqlite3_column_text(existingIdsStmt, 0) {
                                    existingIds.insert(String(cString: c))
                                }
                            }
                            sqlite3_reset(existingIdsStmt)

                            for row in rows {
                                existingIds.remove(row.id)
                                try Self.bind(upsertStmt, row)
                                try conn.run(upsertStmt)
                            }
                            if !existingIds.isEmpty {
                                // Keep the retry marker durable if the app exits before the cache pass.
                                try conn.exec("DELETE FROM meta WHERE key='cache_files_sig'")
                            }
                            for vanished in existingIds {
                                bindText(deleteRowStmt, 1, vanished)
                                bindText(deleteRowStmt, 2, r.job.path)
                                try conn.run(deleteRowStmt)
                            }
                            usageChanges += conn.totalChanges - changesBefore
                            try Self.recordFile(fileStmt, r.job.path, r.job.size, r.job.mtime, conn)
                            parsedFiles += 1
                            try batch.fileDone()
                        } else {
                            unreadableLogs.insert(r.job.path)
                        }
                        progress(ImportProgress(done: done, total: total))
                    }
                }
                try batch.commit()
            }

            // T3 caches, newest format first. They only contribute transcripts missing from disk and never override
            // log rows. Skip them whenever the cache files themselves did not change, no previously tracked log
            // disappeared from disk, and no log row was removed (which could uncover a fallback cache row).
            var covered = Set(all.map(\.path))
            let deletedPaths = known.keys.filter { !covered.contains($0) }
            // Failed reads have no files entry to report a later disappearance.
            let cacheFilesSig = Self.digest(
                ["t3-cache-v\(maxT3CacheVersion)"]
                + caches.map { "\($0.path)|\($0.size)|\($0.mtime)" }
                + unreadableLogs.sorted()
            )
            let savedCacheSig = try conn.scalarText("SELECT value FROM meta WHERE key='cache_files_sig'")
            if deletedPaths.isEmpty, savedCacheSig == cacheFilesSig {
                done += caches.count
                progress(ImportProgress(done: done, total: total))
            } else {
                let rates = caches.isEmpty ? nil : await getRates()
                try conn.exec("BEGIN")
                let changesBefore = conn.totalChanges
                var complete = true
                for c in caches {
                    if let rates, let files = try? parseT3Cache(path: c.path, excluding: covered) {
                        for f in files {
                            let project = f.provider == "claude" ? URL(fileURLWithPath: f.path).deletingLastPathComponent().lastPathComponent : nil
                            for row in makeRows(f.records, path: f.path, origin: "t3-cache", project: project, rates: rates) {
                                try Self.bind(upsertStmt, row); try conn.run(upsertStmt)
                            }
                        }
                        // A path seen in a newer cache is not taken again from an older one.
                        covered.formUnion(files.map(\.path))
                        parsedFiles += 1
                    } else {
                        complete = false
                    }
                    done += 1
                    progress(ImportProgress(done: done, total: total))
                }
                usageChanges += conn.totalChanges - changesBefore
                for path in deletedPaths {
                    bindText(deleteFileStmt, 1, path)
                    try conn.run(deleteFileStmt)
                }
                let sigStmt = try conn.prepare("INSERT OR REPLACE INTO meta VALUES ('cache_files_sig', ?)")
                defer { sqlite3_finalize(sigStmt) }
                bindText(sigStmt, 1, complete ? cacheFilesSig : "")
                try conn.run(sigStmt)
                try conn.exec("COMMIT")
            }

            if let cursorCache {
                let sig = Self.digest(["\(cursorCache.path)|\(cursorCache.size)|\(cursorCache.mtime)"])
                if try conn.scalarText("SELECT value FROM meta WHERE key='cursor_cache_sig'") != sig {
                    let rates = await getRates()
                    try conn.exec("BEGIN")
                    let changesBefore = conn.totalChanges
                    let parsed = try? CursorUsage.parseT3AccountCache(path: cursorCache.path)
                    if let batches = parsed {
                        for b in batches {
                            let src = "cursor-account:\(b.accountKey)"
                            for row in makeRows(b.records, path: src, origin: "t3-cache", project: nil, rates: rates) {
                                try Self.bind(upsertStmt, row); try conn.run(upsertStmt)
                            }
                        }
                        parsedFiles += 1
                    }
                    usageChanges += conn.totalChanges - changesBefore
                    let metaStmt = try conn.prepare("INSERT OR REPLACE INTO meta VALUES ('cursor_cache_sig', ?)")
                    defer { sqlite3_finalize(metaStmt) }
                    bindText(metaStmt, 1, parsed == nil ? "" : sig)
                    try conn.run(metaStmt)
                    try conn.exec("COMMIT")
                }
                done += 1
                progress(ImportProgress(done: done, total: total))
            }
        } catch {
            try? conn.exec("ROLLBACK")   // no-op error when no transaction is open
            throw error
        }

        usageChanges += try await importCursorAPI(conn, upsertStmt: upsertStmt)
        usageChanges += try await resolveTiers(conn)
        usageChanges += try await reprice(conn)
        let after = countRows ? try conn.scalarInt("SELECT count(*) FROM usage") : 0
        if usageChanges > 0 {
            _ = try? conn.scalarText("PRAGMA wal_checkpoint(PASSIVE)")
        }
        return ImportOutcome(parsedFiles: parsedFiles, newRows: after - before, totalRows: after, changed: usageChanges > 0)
    }

    // MARK: - Steps

    /// Migrates the store when parsing or pricing semantics change. Upgrades from v3/v4/v5 add `cache_write_1h`
    /// and re-index files on disk and T3 scan caches in place so retained history stays intact.
    /// Returns `false` if the database has a newer schema version than this build and must be left untouched.
    static func migrate(_ conn: SQLiteConnection) throws -> Bool {
        try conn.exec("CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT)")
        let current = try conn.scalarText("SELECT value FROM meta WHERE key='schema_version'")
        if let cur = current.flatMap(Int.init), let target = Int(UsageStore.schemaVersion), cur > target {
            NSLog("Burn: skipping import (usage.sqlite schema v\(cur) is newer than v\(target))")
            return false
        }
        if current == "3" || current == "4" || current == "5" {
            try conn.exec("BEGIN")
            do {
                if try conn.scalarInt("SELECT count(*) FROM pragma_table_info('usage') WHERE name='cache_write_1h'") == 0 {
                    try conn.exec("ALTER TABLE usage ADD COLUMN cache_write_1h INTEGER NOT NULL DEFAULT 0")
                }
                if current == "3" || current == "4" {
                    try conn.exec("DELETE FROM usage WHERE provider = 'antigravity'")
                }
                try conn.exec("DELETE FROM files; DELETE FROM meta WHERE key IN ('cache_sig', 'cache_files_sig', 'rates_hash', 'rates_stamp')")
                try conn.exec("INSERT OR REPLACE INTO meta VALUES ('schema_version', '\(UsageStore.schemaVersion)')")
                try conn.exec("COMMIT")
            } catch {
                try? conn.exec("ROLLBACK")
                throw error
            }
        } else if current != UsageStore.schemaVersion {
            try conn.exec("BEGIN")
            do {
                try conn.exec("DROP VIEW IF EXISTS daily; DROP TABLE IF EXISTS usage; DROP TABLE IF EXISTS files; DELETE FROM meta")
                try conn.exec(UsageStore.schema)
                try conn.exec("INSERT INTO meta VALUES ('schema_version', '\(UsageStore.schemaVersion)')")
                try conn.exec("COMMIT")
            } catch {
                try? conn.exec("ROLLBACK")
                throw error
            }
        }
        try conn.exec(UsageStore.schema)
        return true
    }

    /// Incrementally syncs Cursor billed usage events from Cursor's DashboardService API.
    /// Failures are logged and ignored so offline or signed-out states never break local log imports.
    private func importCursorAPI(_ conn: SQLiteConnection, upsertStmt: OpaquePointer) async throws -> Int {
        guard let token = await CursorUsage.resolveAccessToken() else { return 0 }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let savedAccount = try conn.scalarText("SELECT value FROM meta WHERE key='cursor_sync_account'")
        let savedUntil = try conn.scalarText("SELECT value FROM meta WHERE key='cursor_sync_until_ms'").flatMap(Int64.init)
        let savedAt = try conn.scalarText("SELECT value FROM meta WHERE key='cursor_sync_at_ms'").flatMap(Int64.init)
        let jwtAccount = CursorUsage.accountKey(fromJWT: token)

        if let jwtAccount, savedAccount == jwtAccount, let savedAt, nowMs - savedAt < CursorUsage.minRefreshIntervalMs {
            return 0
        }
        let sameAccount = jwtAccount == nil ? (savedAccount != nil) : (savedAccount == jwtAccount)
        var sinceMs: Int64 = sameAccount ? min(nowMs, max(0, (savedUntil ?? 0) - CursorUsage.overlapMs)) : 0

        let batch: CursorUsage.AccountBatch
        do {
            let first = try await CursorUsage.fetchAccountUsage(token: token, sinceMs: sinceMs, untilMs: nowMs)
            if sinceMs > 0, first.accountKey != savedAccount {
                sinceMs = 0
                batch = try await CursorUsage.fetchAccountUsage(token: token, sinceMs: 0, untilMs: nowMs)
            } else {
                batch = first
            }
        } catch {
            NSLog("Burn: cursor usage sync failed: \(error)")
            return 0
        }

        let rates = await getRates()
        let source = "cursor-account:\(batch.accountKey)"
        let existingStmt = try conn.prepare("SELECT id FROM usage WHERE source = ? AND origin = 'api' AND ts_ms >= ? AND ts_ms <= ?")
        let deleteRow = try conn.prepare("DELETE FROM usage WHERE id = ? AND source = ? AND origin = 'api'")
        let metaStmt = try conn.prepare("INSERT OR REPLACE INTO meta VALUES (?, ?)")
        defer { sqlite3_finalize(existingStmt); sqlite3_finalize(deleteRow); sqlite3_finalize(metaStmt) }

        try conn.exec("BEGIN")
        do {
            let changesBefore = conn.totalChanges
            var existingIds = Set<String>()
            bindText(existingStmt, 1, source)
            sqlite3_bind_int64(existingStmt, 2, sinceMs)
            sqlite3_bind_int64(existingStmt, 3, nowMs)
            while sqlite3_step(existingStmt) == SQLITE_ROW {
                if let c = sqlite3_column_text(existingStmt, 0) { existingIds.insert(String(cString: c)) }
            }
            sqlite3_reset(existingStmt)

            var newIds = Set<String>(minimumCapacity: batch.records.count)
            for row in makeRows(batch.records, path: source, origin: "api", project: nil, rates: rates) {
                newIds.insert(row.id)
                try Self.bind(upsertStmt, row); try conn.run(upsertStmt)
            }
            for vanished in existingIds where !newIds.contains(vanished) {
                bindText(deleteRow, 1, vanished)
                bindText(deleteRow, 2, source)
                try conn.run(deleteRow)
            }
            let delta = conn.totalChanges - changesBefore

            for (k, v) in [
                ("cursor_sync_account", batch.accountKey),
                ("cursor_sync_until_ms", String(nowMs)),
                ("cursor_sync_at_ms", String(nowMs)),
            ] {
                bindText(metaStmt, 1, k); bindText(metaStmt, 2, v)
                try conn.run(metaStmt)
            }
            try conn.exec("COMMIT")
            return delta
        } catch {
            try? conn.exec("ROLLBACK")
            throw error
        }
    }

    /// Fills in the speed of Codex turns that carry no `thread_settings_applied`, from T3's database.
    private func resolveTiers(_ conn: SQLiteConnection) async throws -> Int {
        // Covering scan on `usage_pending_tier` avoids touching the main table when nothing changed.
        let idQuery = try conn.prepare("SELECT id FROM usage WHERE tier_turn IS NOT NULL AND session_id IS NOT NULL ORDER BY id")
        var pendingIds: [String] = []
        while sqlite3_step(idQuery) == SQLITE_ROW {
            if let c = sqlite3_column_text(idQuery, 0) { pendingIds.append(String(cString: c)) }
        }
        sqlite3_finalize(idQuery)
        guard !pendingIds.isEmpty else { return 0 }

        let dbStamp = CodexTierResolver.dbStamp()
        let currentSig = Self.digest([dbStamp] + pendingIds)
        if try conn.scalarText("SELECT value FROM meta WHERE key='tier_sig'") == currentSig { return 0 }

        let find = try conn.prepare("SELECT id, session_id, tier_turn, model, rate_model, input, cache_read, cache_write, cache_write_1h, output, reported_cost FROM usage WHERE tier_turn IS NOT NULL AND session_id IS NOT NULL")
        struct Pending { let id, session, turn, model: String; let rateModel: String?; let t: [Int64]; let reported: Double? }
        var pending: [Pending] = []
        pending.reserveCapacity(pendingIds.count)
        while sqlite3_step(find) == SQLITE_ROW {
            func t(_ i: Int32) -> String? { sqlite3_column_text(find, i).map { String(cString: $0) } }
            pending.append(Pending(id: t(0)!, session: t(1)!, turn: t(2)!, model: t(3) ?? "", rateModel: t(4),
                                   t: (5...9).map { sqlite3_column_int64(find, Int32($0)) },
                                   reported: sqlite3_column_type(find, 10) == SQLITE_NULL ? nil : sqlite3_column_double(find, 10)))
        }
        sqlite3_finalize(find)
        let resolved = CodexTierResolver.resolve(Set(pending.map { CodexTierResolver.Request(session: $0.session, turn: $0.turn, model: $0.model) }).sorted { $0.turn < $1.turn })
        let remaining = pending.filter { resolved[CodexTierResolver.Request(session: $0.session, turn: $0.turn, model: $0.model)] == nil }
        let sig = Self.digest([dbStamp] + remaining.map(\.id).sorted())
        guard !resolved.isEmpty else {
            try conn.exec("INSERT OR REPLACE INTO meta VALUES ('tier_sig', '\(sig)')")
            return 0
        }
        let rates = await getRates()
        let update = try conn.prepare("UPDATE usage SET speed=?, tier_turn=NULL, cost_usd=? WHERE id=?")
        defer { sqlite3_finalize(update) }
        try conn.exec("BEGIN")
        do {
            let changesBefore = conn.totalChanges
            for p in pending {
                guard let speed = resolved[CodexTierResolver.Request(session: p.session, turn: p.turn, model: p.model)] else { continue }
                let cost = rates.cost(model: p.model, rateModel: p.rateModel, speed: speed, uncached: p.t[0], cached: p.t[1],
                                      cacheCreation: p.t[2], cacheCreation1h: p.t[3], output: p.t[4], reported: p.reported)
                bindText(update, 1, speed.rawValue); sqlite3_bind_double(update, 2, cost); bindText(update, 3, p.id)
                try conn.run(update)
            }
            let delta = conn.totalChanges - changesBefore
            try conn.exec("INSERT OR REPLACE INTO meta VALUES ('tier_sig', '\(sig)')")
            try conn.exec("COMMIT")
            return delta
        } catch {
            try? conn.exec("ROLLBACK")
            throw error
        }
    }

    /// Recomputes every stored cost when the rate table (or T3's price overrides) changed since the last import.
    private func reprice(_ conn: SQLiteConnection) async throws -> Int {
        // Check stamp only when rates weren't already loaded earlier in this run.
        let currentStamp = activeRates == nil ? ModelRates.sourceStamp() : activeRatesStamp
        let storedHash = try conn.scalarText("SELECT value FROM meta WHERE key='rates_hash'")
        if activeRates == nil, let currentStamp, let storedHash,
           try conn.scalarText("SELECT value FROM meta WHERE key='rates_stamp'") == "\(currentStamp)|\(storedHash)" {
            return 0
        }
        let rates = await getRates()
        let preLoadStamp = activeRatesStamp
        if storedHash == rates.hash {
            if let preLoadStamp {
                let s = try conn.prepare("INSERT OR REPLACE INTO meta VALUES ('rates_stamp', ?)")
                defer { sqlite3_finalize(s) }
                bindText(s, 1, "\(preLoadStamp)|\(rates.hash)")
                try conn.run(s)
            }
            return 0
        }
        // An unusable table (offline, no cache) must not zero out costs that were priced earlier. Rows imported now
        // are unpriced, so forget the stored hash: the next run with real rates re-prices everything.
        if rates.table.isEmpty {
            try conn.exec("DELETE FROM meta WHERE key IN ('rates_hash', 'rates_stamp')")
            return 0
        }
        let find = try conn.prepare("SELECT id, model, rate_model, speed, input, cache_read, cache_write, cache_write_1h, output, reported_cost, cost_usd FROM usage")
        let update = try conn.prepare("UPDATE usage SET cost_usd=? WHERE id=?")
        defer { sqlite3_finalize(update) }
        var changes: [(String, Double)] = []
        while sqlite3_step(find) == SQLITE_ROW {
            func t(_ i: Int32) -> String? { sqlite3_column_text(find, i).map { String(cString: $0) } }
            let cost = rates.cost(
                model: t(1) ?? "", rateModel: t(2), speed: Speed(rawValue: t(3) ?? "") ?? .standard,
                uncached: sqlite3_column_int64(find, 4), cached: sqlite3_column_int64(find, 5),
                cacheCreation: sqlite3_column_int64(find, 6), cacheCreation1h: sqlite3_column_int64(find, 7),
                output: sqlite3_column_int64(find, 8),
                reported: sqlite3_column_type(find, 9) == SQLITE_NULL ? nil : sqlite3_column_double(find, 9))
            if cost != sqlite3_column_double(find, 10) { changes.append((t(0)!, cost)) }
        }
        sqlite3_finalize(find)
        try conn.exec("BEGIN")
        do {
            let changesBefore = conn.totalChanges
            for (id, cost) in changes {
                sqlite3_bind_double(update, 1, cost); bindText(update, 2, id)
                try conn.run(update)
            }
            let delta = conn.totalChanges - changesBefore
            try conn.exec("INSERT OR REPLACE INTO meta VALUES ('rates_hash', '\(rates.hash)')")
            if let preLoadStamp {
                let s = try conn.prepare("INSERT OR REPLACE INTO meta VALUES ('rates_stamp', ?)")
                defer { sqlite3_finalize(s) }
                bindText(s, 1, "\(preLoadStamp)|\(rates.hash)")
                try conn.run(s)
            } else {
                try conn.exec("DELETE FROM meta WHERE key='rates_stamp'")
            }
            try conn.exec("COMMIT")
            return delta
        } catch {
            try? conn.exec("ROLLBACK")
            throw error
        }
    }

    // MARK: - Helpers

    private static func digest(_ parts: [String]) -> String {
        var h = SHA256()
        for p in parts { h.update(data: Data(p.utf8)); h.update(data: Data([0])) }
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func knownFiles(_ conn: SQLiteConnection) throws -> [String: (Int64, Double)] {
        let s = try conn.prepare("SELECT path, size, mtime FROM files")
        defer { sqlite3_finalize(s) }
        var out: [String: (Int64, Double)] = [:]
        while sqlite3_step(s) == SQLITE_ROW, let c = sqlite3_column_text(s, 0) {
            out[String(cString: c)] = (sqlite3_column_int64(s, 1), sqlite3_column_double(s, 2))
        }
        return out
    }

    private static func fileStat(_ path: String) -> (Int64, Double)? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return (Int64(st.st_size), Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9)
    }

    /// Every `*.jsonl` below `root`, hidden directories included (T3 walks them too).
    private static func discover(_ root: String, kind: Job.Kind) -> [Job] {
        guard let e = FileManager.default.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: nil) else { return [] }
        var out: [Job] = []
        for case let url as URL in e where url.pathExtension == "jsonl" {
            guard let (size, mtime) = fileStat(url.path) else { continue }
            out.append(Job(path: url.path, size: size, mtime: mtime, kind: kind))
        }
        return out
    }

    /// Antigravity conversation `.db` files; fingerprint includes `-wal` so live turns trigger re-import.
    private static func discoverAntigravity(home: String) -> [Job] {
        var seen = Set<String>()
        var out: [Job] = []
        for dir in AntigravityUsage.conversationDirectories(home: home) {
            guard let e = FileManager.default.enumerator(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: [.isSymbolicLinkKey]) else { continue }
            for case let url as URL in e where url.pathExtension == "db" {
                if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { continue }
                let canonical = url.resolvingSymlinksInPath().path
                guard seen.insert(canonical).inserted, let (size, mtime) = fileStat(canonical) else { continue }
                let wal = fileStat(canonical + "-wal")
                out.append(Job(path: canonical, size: size + (wal?.0 ?? 0), mtime: max(mtime, wal?.1 ?? 0), kind: .antigravity))
            }
        }
        return out
    }

    /// T3's Cursor account cache (`usage-cursor-account-cache-v2.json`), if present.
    private static func t3CursorCache(in dir: String) -> Job? {
        let p = dir + "/usage-cursor-account-cache-v2.json"
        return fileStat(p).map { Job(path: p, size: $0.0, mtime: $0.1, kind: .claude) }
    }

    /// T3 scan caches, newest format first.
    private static func t3Caches(in dir: String) -> [Job] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        return names.filter { $0.hasPrefix("usage-scan-cache") && $0.hasSuffix(".json") }
            .sorted { (t3CacheVersion($0), $0) > (t3CacheVersion($1), $1) }
            .compactMap { n -> Job? in
                let p = dir + "/" + n
                return fileStat(p).map { Job(path: p, size: $0.0, mtime: $0.1, kind: .claude) }
            }
    }

    private static func recordFile(_ s: OpaquePointer, _ path: String, _ size: Int64, _ mtime: Double,
                                   _ conn: SQLiteConnection) throws {
        bindText(s, 1, path)
        sqlite3_bind_int64(s, 2, size)
        sqlite3_bind_double(s, 3, mtime)
        try conn.run(s)
    }

    private static func bind(_ s: OpaquePointer, _ r: UsageRow) throws {
        bindText(s, 1, r.id); bindText(s, 2, r.provider); bindText(s, 3, r.model)
        sqlite3_bind_int64(s, 4, r.tsMs); bindText(s, 5, r.ts); bindText(s, 6, r.day)
        bindText(s, 7, r.session); bindText(s, 8, r.project)
        sqlite3_bind_int64(s, 9, r.totals.uncached); sqlite3_bind_int64(s, 10, r.totals.cached)
        sqlite3_bind_int64(s, 11, r.totals.cacheCreation); sqlite3_bind_int64(s, 12, r.totals.output)
        sqlite3_bind_int64(s, 13, r.totals.reasoning); bindText(s, 14, r.speed.rawValue)
        if let c = r.reportedCost { sqlite3_bind_double(s, 15, c) } else { sqlite3_bind_null(s, 15) }
        bindText(s, 16, r.rateModel); bindText(s, 17, r.tierTurn)
        sqlite3_bind_double(s, 18, r.cost); bindText(s, 19, r.origin); bindText(s, 20, r.source)
        sqlite3_bind_int64(s, 21, r.totals.cacheCreation1h)
    }
}

/// Groups several files into one transaction.
private final class Batch {
    private let conn: SQLiteConnection
    private var pending = 0
    init(_ conn: SQLiteConnection) { self.conn = conn }
    func open() throws { if pending == 0 { try conn.exec("BEGIN"); pending = 1 } }
    func fileDone() throws { pending += 1; if pending > 40 { try commit() } }
    func commit() throws { if pending > 0 { try conn.exec("COMMIT"); pending = 0 } }
}
