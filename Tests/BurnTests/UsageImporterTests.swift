import Foundation
import Testing
@testable import Burn

@Suite("Usage importer and T3 cache")
struct UsageImporterTests {
    @Test func parseT3CacheSupportsV19AndRejectsV20() throws {
        let v19 = """
        {
          "version": 19,
          "models": ["claude-opus-5-5", "gpt-6-astra"],
          "sessions": ["sess-1"],
          "files": {
            "/Users/me/.claude/projects/demo/a.jsonl": {
              "p": "claude", "s": 100, "m": 1000, "fi": "1:2", "o": 100, "gl": 64, "gh": 123, "cs": null,
              "r": [[1792429897055, 0, 0, 2, 10216, 21049, 183, 92, "msg_1:req_1", null, 0, null, null, 21049]],
              "t": []
            },
            "/Users/me/.codex/sessions/2026/09/07/rollout.jsonl.zst": {
              "p": "codex", "s": 200, "m": 2000, "fi": "1:3", "o": 200, "gl": 64, "gh": 456, "cs": null,
              "r": [[1788768647057, 1, 0, 31575, 0, 0, 153, 0, "[\\"codex\\",\\"sess-1\\",\\"resp_1\\"]", null, 0, null, "turn-1"]],
              "t": []
            }
          }
        }
        """
        let dir = FileManager.default.temporaryDirectory
        let v19URL = dir.appendingPathComponent("burn-t3-v19-\(UUID().uuidString).json")
        let v20URL = dir.appendingPathComponent("burn-t3-v20-\(UUID().uuidString).json")
        defer {
            try? FileManager.default.removeItem(at: v19URL)
            try? FileManager.default.removeItem(at: v20URL)
        }
        try v19.write(to: v19URL, atomically: true, encoding: .utf8)
        try v19.replacingOccurrences(of: "\"version\": 19", with: "\"version\": 20")
            .write(to: v20URL, atomically: true, encoding: .utf8)

        let files = try parseT3Cache(path: v19URL.path)
        #expect(files.count == 2)
        let claude = try #require(files.first { $0.provider == "claude" })
        #expect(claude.records.count == 1)
        #expect(claude.records[0].totals.cacheCreation1h == 21049)

        let codex = try #require(files.first { $0.provider == "codex" })
        #expect(codex.records.count == 1)
        #expect(codex.records[0].totals.uncached == 31575)
        #expect(codex.records[0].tierTurn == "turn-1")

        #expect(try parseT3Cache(path: v20URL.path).isEmpty)
    }

    @Test func migratePreservesNewerSchemaWithoutDroppingUsage() throws {
        let dbURL = FileManager.default.temporaryDirectory.appendingPathComponent("burn-migrate-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: dbURL) }

        let conn = try SQLiteConnection(path: dbURL.path)
        try conn.exec("CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT)")
        try conn.exec(UsageStore.schema)
        try conn.exec("INSERT INTO meta VALUES ('schema_version', '99')")
        try conn.exec("""
            INSERT INTO usage (id, provider, ts_ms, ts, day, cost_usd, origin)
            VALUES ('keep-me', 'codex', 1, '2026-09-07T10:00:00', '2026-09-07', 42.5, 't3-cache')
            """)

        let shouldImport = try UsageImporter.migrate(conn)
        #expect(shouldImport == false)
        #expect(try conn.scalarInt("SELECT count(*) FROM usage WHERE id = 'keep-me'") == 1)
        #expect(try conn.scalarText("SELECT value FROM meta WHERE key = 'schema_version'") == "99")
    }

    @Test func parseT3CacheSkipsExcludedPaths() throws {
        let json = """
        {
          "version": 19,
          "models": ["claude-opus-5-5"],
          "sessions": ["sess-1"],
          "files": {
            "/covered/a.jsonl": {
              "p": "claude", "s": 100, "m": 1000,
              "r": [[1792429897055, 0, 0, 2, 10, 20, 30, 0, "m1:r1", null, 0, null, null, 0]],
              "t": []
            },
            "/missing/b.jsonl": {
              "p": "claude", "s": 200, "m": 2000,
              "r": [[1792429897055, 0, 0, 5, 10, 20, 30, 0, "m2:r2", null, 0, null, null, 0]],
              "t": []
            }
          }
        }
        """
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("burn-t3-excl-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try json.write(to: url, atomically: true, encoding: .utf8)

        let files = try parseT3Cache(path: url.path, excluding: ["/covered/a.jsonl"])
        #expect(files.map(\.path) == ["/missing/b.jsonl"])
    }

    @Test func summariesAggregateAccuratelyAcrossPeriodsInSinglePass() throws {
        let dbURL = FileManager.default.temporaryDirectory.appendingPathComponent("burn-summary-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: dbURL) }

        let conn = try SQLiteConnection(path: dbURL.path)
        try conn.exec(UsageStore.schema)

        var cal = Calendar.current
        cal.firstWeekday = 2
        cal.minimumDaysInFirstWeek = 4
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let todayStart = cal.startOfDay(for: now)
        let tToday1 = Int64(todayStart.addingTimeInterval(3700).timeIntervalSince1970 * 1000)
        let tToday2 = Int64(todayStart.addingTimeInterval(3900).timeIntervalSince1970 * 1000)
        let tWeek = Int64(cal.date(byAdding: .day, value: -3, to: todayStart)!.addingTimeInterval(1800).timeIntervalSince1970 * 1000)
        let tOld = Int64(cal.date(byAdding: .day, value: -45, to: todayStart)!.addingTimeInterval(1800).timeIntervalSince1970 * 1000)

        try conn.exec("""
            INSERT INTO usage (id, provider, model, ts_ms, ts, day, input, cache_read, cache_write, output, cost_usd, origin) VALUES
              ('r1', 'claude', 'claude-opus-5-6', \(tToday1), '2026-05-28T01:01:40', '2026-05-28', 100, 200, 50, 50, 1.5, 'log'),
              ('r2', 'codex',  'gpt-6.3-astra',   \(tToday2), '2026-05-28T01:05:00', '2026-05-28', 300, 0,   0,  100, 2.25, 'log'),
              ('r3', 'claude', '',                \(tWeek),   '2026-05-25T00:30:00', '2026-05-25', 50,  0,   0,  50,  0.5, 'log'),
              ('r4', 'cursor', 'claude-opus-5-6', \(tOld),    '2026-04-13T00:30:00', '2026-04-13', 10,  0,   0,  10,  3.0, 'api'),
              ('r5', 'bogus',  'ignored-model',   \(tToday1), '2026-05-28T01:01:40', '2026-05-28', 999, 0,   0,  999, 99.0, 'log');
            """)

        let db = UsageDatabase(path: dbURL.path)
        let (allSummaries, hasUsage) = try db.summaries(for: Period.allCases, now: now)
        #expect(hasUsage == true)

        let today = try #require(allSummaries[.today])
        #expect(abs(today.cost - 3.75) < 1e-9)
        #expect(today.tokens == 800)
        #expect(abs((today.byProvider[.claude] ?? 0) - 1.5) < 1e-9)
        #expect(abs((today.byProvider[.codex] ?? 0) - 2.25) < 1e-9)
        #expect(today.costByModel["ignored-model"] == nil)

        let week = try #require(allSummaries[.week])
        #expect(abs(week.cost - 4.25) < 1e-9)
        #expect(week.tokens == 900)
        #expect(abs((week.costByModel["Unknown model"] ?? 0) - 0.5) < 1e-9)

        let all = try #require(allSummaries[.all])
        #expect(abs(all.cost - 7.25) < 1e-9)
        #expect(all.tokens == 920)
        #expect(abs((all.costByModel["claude-opus-5-6"] ?? 0) - 4.5) < 1e-9)
    }
}
