import Foundation
import SQLite3
import Testing
@testable import Burn

@Suite("Cursor usage and limits")
struct CursorTests {
    @Test func rateModelNormalization() {
        #expect(CursorUsage.rateModel(for: "composer-2.5-fast") == "composer-2.5")
        #expect(CursorUsage.rateModel(for: "claude-fable-5-1-thinking-high") == "claude-fable-5-1")
        #expect(CursorUsage.rateModel(for: "gpt-6.3-astra-high") == "gpt-6.3-astra")
        #expect(CursorUsage.rateModel(for: "cursor-grok-4.5-low-fast") == "xai/grok-4.5")
        #expect(CursorUsage.rateModel(for: "grok-4.5-thinking-xhigh-fast") == "xai/grok-4.5")
        #expect(CursorUsage.rateModel(for: "gemini-4-neon-medium") == "gemini-4-neon")
        #expect(CursorUsage.rateModel(for: "default") == "default")
    }

    @Test func jwtAccountKeyMatchesT3Hash() {
        // Payload: {"sub":"auth0|user_test_123"}
        let jwt = "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJhdXRoMHx1c2VyX3Rlc3RfMTIzIn0.sig"
        #expect(CursorUsage.accountKey(fromJWT: jwt) == "0a2321ca95dade87b8b838383ff6d3b749e478f9edf06aa1d3e3d8de935580a9")
        #expect(CursorUsage.accountKey(fromJWT: "not-a-jwt") == nil)
    }

    @Test func billedEventIdentityMatchesV8JsonStringify() {
        let totals = TokenTotals(uncached: 42211, cached: 32064, cacheCreation: 0, output: 10314, reasoning: 0)
        let ident = CursorUsage.billedEventIdentity(
            teamId: nil,
            tsMs: 1794271680917,
            model: "composer-2.5-fast",
            sessionId: "agent-test-123",
            totals: totals,
            reportedCost: 0.1745355
        )
        #expect(
            ident
                == #"[1794271680917,"composer-2.5-fast","agent-test-123",{"uncachedInputTokens":42211,"cachedInputTokens":32064,"cacheCreationTokens":0,"outputTokens":10314,"reasoningTokens":0},0.1745355]"#
        )

        let intCost = CursorUsage.billedEventIdentity(
            teamId: 42,
            tsMs: 1000,
            model: "default",
            sessionId: "",
            totals: TokenTotals(),
            reportedCost: 2.0
        )
        #expect(
            intCost
                == #"[42,1000,"default","",{"uncachedInputTokens":0,"cachedInputTokens":0,"cacheCreationTokens":0,"outputTokens":0,"reasoningTokens":0},2]"#
        )

        let nullCost = CursorUsage.billedEventIdentity(
            teamId: nil,
            tsMs: 1000,
            model: "default",
            sessionId: "",
            totals: TokenTotals(),
            reportedCost: nil
        )
        #expect(nullCost.hasSuffix(",null]"))
    }

    @Test func boundaryOverlapAndPaginationDedup() throws {
        #expect(CursorUsage.boundaryOverlap(prev: ["a", "b", "c"], curr: ["b", "c", "d"]) == 2)
        #expect(CursorUsage.boundaryOverlap(prev: ["a", "b"], curr: ["c", "d"]) == 0)

        let e1: [String: Any] = [
            "timestamp": "1797241560000",
            "model": "gpt-6.3-astra-high",
            "conversationId": "conv-1",
            "tokenUsage": [
                "inputTokens": 100,
                "cacheReadTokens": 500,
                "cacheWriteTokens": 20,
                "outputTokens": 50,
                "totalCents": 125.5,
            ],
        ]
        let e2: [String: Any] = [
            "timestamp": "1797241550000",
            "model": "composer-2.5-fast",
            "conversationId": "conv-2",
            "tokenUsage": [
                "inputTokens": 10,
                "outputTokens": 5,
                "totalCents": 0,
            ],
        ]
        let e3NoTokens: [String: Any] = [
            "timestamp": "1797241540000",
            "model": "default",
        ]
        // Page 2 overlaps e2 from end of page 1; totalUsageEventsCount is 3 (e1, e2, e3NoTokens).
        let records = try CursorUsage.parseScopePages(
            pages: [[e1, e2], [e2, e3NoTokens]],
            totalCount: 3,
            accountKey: "acct",
            teamId: nil,
            sinceMs: 1797241500000,
            untilMs: 1797241600000
        )
        #expect(records.count == 2)
        #expect(records[0].model == "gpt-6.3-astra-high")
        #expect(records[0].rateModel == "gpt-6.3-astra")
        #expect(records[0].reportedCost == 1.255)
        #expect(records[0].totals == TokenTotals(uncached: 100, cached: 500, cacheCreation: 20, output: 50, reasoning: 0))
        #expect(records[0].dedupeKey?.hasPrefix("cursor-account:acct:") == true)
        #expect(records[0].dedupeKey?.hasSuffix(":0") == true)
        #expect(records[1].model == "composer-2.5-fast")
        #expect(records[1].reportedCost == 0.0)
    }

    @Test func identicalEventsIncrementOccurrenceSuffix() throws {
        let ev: [String: Any] = [
            "timestamp": "1797241560000",
            "model": "gpt-6.3-astra-high",
            "tokenUsage": ["inputTokens": 10, "outputTokens": 5, "totalCents": 10],
        ]
        let records = try CursorUsage.parseScopePages(
            pages: [[ev, ev]],
            totalCount: 2,
            accountKey: "acct",
            teamId: nil,
            sinceMs: 0,
            untilMs: 2_000_000_000_000
        )
        #expect(records.count == 2)
        #expect(records[0].dedupeKey?.hasSuffix(":0") == true)
        #expect(records[1].dedupeKey?.hasSuffix(":1") == true)
        #expect(records[0].dedupeKey != records[1].dedupeKey)
    }

    @Test func parseT3AccountCacheV2() {
        let json = """
        {
          "version": 2,
          "strings": ["composer-2.5-fast", "agent-1"],
          "accounts": {
            "api-key:abc": {
              "accountKey": "acct123",
              "sinceMs": 1000,
              "untilMs": 2000,
              "fetchedAtMs": 2000,
              "records": [
                [1500, 0, 1, 100, 200, 30, 40, 0.5, "cursor-account:acct123:deadbeef:0"],
                [1600, 0, 1, 50, 0, 0, 10, null, "cursor-account:acct123:cafebabe:0"]
              ]
            }
          }
        }
        """
        let batches = CursorUsage.parseT3AccountCache(data: Data(json.utf8))
        #expect(batches.count == 1)
        #expect(batches[0].accountKey == "acct123")
        #expect(batches[0].records.count == 2)
        #expect(batches[0].records[0].rateModel == "composer-2.5")
        #expect(batches[0].records[0].reportedCost == 0.5)
        #expect(batches[0].records[1].reportedCost == nil)
        #expect(batches[0].records[1].totals == TokenTotals(uncached: 50, cached: 0, cacheCreation: 0, output: 10, reasoning: 0))
    }

    @Test func cursorLimitsIncludesAutoWindow() throws {
        let json: [String: Any] = [
            "billingCycleEnd": "1800000000000",
            "planUsage": [
                "totalPercentUsed": 51.2,
                "autoPercentUsed": 0.1,
                "apiPercentUsed": 100,
            ],
        ]
        let limits = try CursorLimitsFetcher.parse(json, membership: "pro")
        #expect(limits.plan == "Pro")
        #expect(limits.windows.map(\.id) == ["total", "auto", "api"])
        #expect(limits.windows.map(\.label) == ["Month", "Auto", "API"])
        #expect(limits.windows[1].percent == 0.1)
    }

    @Test func usageDatabaseIncludesCursorSpend() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("burn-cursor-db-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbPath = dir.appendingPathComponent("usage.sqlite").path
        let now = Date()
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)

        do {
            let conn = try SQLiteConnection(path: dbPath)
            try conn.exec(UsageStore.schema)
            let stmt = try conn.prepare(
                "INSERT INTO usage (id, provider, model, ts_ms, ts, day, input, cache_read, cache_write, output, reasoning, speed, cost_usd, origin, source) VALUES (?, ?, ?, ?, '2026-12-14T10:00:00', '2026-12-14', ?, ?, ?, ?, 0, 'standard', ?, 'api', 'cursor-account:acct')"
            )
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, "cursor-account:acct:h1:0")
            bindText(stmt, 2, "cursor")
            bindText(stmt, 3, "gpt-6.3-astra-high")
            sqlite3_bind_int64(stmt, 4, nowMs)
            sqlite3_bind_int64(stmt, 5, 100)
            sqlite3_bind_int64(stmt, 6, 900)
            sqlite3_bind_int64(stmt, 7, 50)
            sqlite3_bind_int64(stmt, 8, 25)
            sqlite3_bind_double(stmt, 9, 12.34)
            try conn.run(stmt)
        }

        let summary = try UsageDatabase(path: dbPath).summary(for: .today, now: now)
        #expect(summary.byProvider[.cursor] == 12.34)
        #expect(summary.cost == 12.34)
        #expect(summary.tokens == 1075)

        // The 24h period rolls: usage counts for exactly a day, across midnight.
        let almostDay = try UsageDatabase(path: dbPath).summary(for: .today, now: now.addingTimeInterval(24 * 3600 - 60))
        #expect(almostDay.cost == 12.34)
        #expect(almostDay.buckets.count == 25)
        #expect(almostDay.buckets.first?.total == 12.34 || almostDay.buckets[1].total == 12.34)
        let overDay = try UsageDatabase(path: dbPath).summary(for: .today, now: now.addingTimeInterval(24 * 3600 + 60))
        #expect(overDay.cost == 0)
    }
}
