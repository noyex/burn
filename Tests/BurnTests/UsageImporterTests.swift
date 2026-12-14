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
}
