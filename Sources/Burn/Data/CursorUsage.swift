import CryptoKit
import Foundation
import SQLite3

// Port of T3 Code's Cursor account usage reader (`CursorAccountUsage`, `CursorUsageAccounts`).
// Fetches billed token events from Cursor's DashboardService API and also decodes T3's local
// `usage-cursor-account-cache-v2.json` as an offline / T3-only fallback.

enum CursorUsage {
    static let baseURL = "https://api2.cursor.sh"
    static let defaultDBPath = NSHomeDirectory() + "/Library/Application Support/Cursor/User/globalStorage/state.vscdb"
    /// Overlap window re-fetched on incremental syncs (1 hour, matching T3's `KR = 36e5`).
    static let overlapMs: Int64 = 3_600_000
    /// Minimum interval between live API syncs for the same account (60 seconds, matching T3).
    static let minRefreshIntervalMs: Int64 = 60_000
    private static let pageSize = 1000

    enum FetchError: Error, Equatable {
        case invalidAuth
        case tokenExpired
        case http(Int)
        case badResponse(String)
    }

    struct AccountBatch: Sendable {
        let accountKey: String
        let records: [UsageRecord]
    }

    // MARK: - Credentials

    static func hasLocalCredentials(
        env: [String: String] = ProcessInfo.processInfo.environment,
        dbPath: String = defaultDBPath,
        useKeychain: Bool = true
    ) -> Bool {
        if let t = env["CURSOR_AUTH_TOKEN"]?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { return true }
        if let k = env["CURSOR_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines), !k.isEmpty { return true }
        // Check local SQLite first to avoid spawning `/usr/bin/security` when Cursor stores auth in state.vscdb.
        if itemValue("cursorAuth/accessToken", dbPath: dbPath) != nil { return true }
        return useKeychain && keychainItemExists(service: "cursor-access-token", account: "cursor-user")
    }

    static func resolveAccessToken(
        env: [String: String] = ProcessInfo.processInfo.environment,
        dbPath: String = defaultDBPath,
        useKeychain: Bool = true
    ) async -> String? {
        if let t = env["CURSOR_AUTH_TOKEN"]?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
            return t
        }
        if useKeychain, let t = await keychainPassword(service: "cursor-access-token", account: "cursor-user") {
            return t
        }
        if let t = itemValue("cursorAuth/accessToken", dbPath: dbPath) {
            return t
        }
        if let key = env["CURSOR_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            return try? await exchangeAPIKey(key)
        }
        return nil
    }

    /// Exchanges a Cursor API key for a short-lived Bearer access token (mirrors T3's `exchangeCursorApiKey`).
    static func exchangeAPIKey(_ apiKey: String) async throws -> String {
        var req = URLRequest(url: URL(string: "\(baseURL)/auth/exchange_user_api_key")!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data("{}".utf8)
        let (status, data) = try await httpData(req)
        if status == 401 || status == 403 { throw FetchError.tokenExpired }
        guard (200..<300).contains(status) else { throw FetchError.http(status) }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = json["accessToken"] as? String, !token.isEmpty
        else { throw FetchError.badResponse("Missing accessToken") }
        return token
    }

    /// Reads one ItemTable value from Cursor's state DB, read-only (Cursor may have it open).
    static func itemValue(_ key: String, dbPath: String = defaultDBPath) -> String? {
        guard FileManager.default.fileExists(atPath: dbPath) else { return nil }
        var db: OpaquePointer?
        let uri = "file:" + (dbPath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? dbPath) + "?mode=ro"
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 1000)
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT value FROM ItemTable WHERE key = ?", -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, key, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        guard sqlite3_step(stmt) == SQLITE_ROW, let c = sqlite3_column_text(stmt, 0) else { return nil }
        let v = String(cString: c).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"")))
        return v.isEmpty ? nil : v
    }

    // MARK: - Model & Identity

    /// Maps a Cursor model slug to its LiteLLM pricing key (mirrors T3's `cursorRateModel`).
    static func rateModel(for model: String) -> String {
        var s = model.hasPrefix("cursor-") ? String(model.dropFirst("cursor-".count)) : model
        if let r = s.range(
            of: #"(?:-thinking)?(?:-(?:none|minimal|low|medium|high|xhigh|max))?(?:-fast)?$"#,
            options: .regularExpression
        ) {
            s.removeSubrange(r)
        }
        return s.hasPrefix("grok-") ? "xai/\(s)" : s
    }

    static func sha256Hex(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Decodes a JWT payload's `sub` claim locally and hashes it identically to T3's `accountKey`.
    static func accountKey(fromJWT token: String) -> String? {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return nil }
        var b64 = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let rem = b64.count % 4
        if rem > 0 { b64.append(String(repeating: "=", count: 4 - rem)) }
        guard let data = Data(base64Encoded: b64),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let sub = json["sub"] as? String, !sub.isEmpty
        else { return nil }
        return sha256Hex(sub)
    }

    /// Serializes a billed event's identity in the exact order and format as V8's `JSON.stringify` in T3.
    static func billedEventIdentity(
        teamId: Int64?,
        tsMs: Int64,
        model: String,
        sessionId: String,
        totals: TokenTotals,
        reportedCost: Double?
    ) -> String {
        var parts: [String] = []
        if let teamId { parts.append(String(teamId)) }
        parts.append(String(tsMs))
        parts.append(jsonString(model))
        parts.append(jsonString(sessionId))
        parts.append(
            "{\"uncachedInputTokens\":\(totals.uncached),\"cachedInputTokens\":\(totals.cached),"
            + "\"cacheCreationTokens\":\(totals.cacheCreation),\"outputTokens\":\(totals.output),"
            + "\"reasoningTokens\":\(totals.reasoning)}"
        )
        parts.append(jsonNullableNumber(reportedCost))
        return "[\(parts.joined(separator: ","))]"
    }

    /// KMP longest suffix of `prev` that matches a prefix of `curr` (mirrors T3's `boundaryOverlap`).
    static func boundaryOverlap(prev: [String], curr: [String]) -> Int {
        guard !prev.isEmpty, !curr.isEmpty else { return 0 }
        let combined = curr + [""] + prev
        var pi = [Int](repeating: 0, count: combined.count)
        for i in 1..<combined.count {
            var j = pi[i - 1]
            while j > 0 && combined[i] != combined[j] { j = pi[j - 1] }
            if combined[i] == combined[j] { j += 1 }
            pi[i] = j
        }
        return pi.last ?? 0
    }

    static func canonicalJSON(_ value: Any) -> String {
        if value is NSNull { return "null" }
        if let s = value as? String { return jsonString(s) }
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
            return jsonNullableNumber(n.doubleValue)
        }
        if let arr = value as? [Any] {
            return "[\(arr.map(canonicalJSON).joined(separator: ","))]"
        }
        if let dict = value as? [String: Any] {
            let body = dict.keys.sorted().map { "\(jsonString($0)):\(canonicalJSON(dict[$0]!))" }.joined(separator: ",")
            return "{\(body)}"
        }
        return "null"
    }

    // MARK: - Live API fetch

    static func fetchAccountUsage(token: String, sinceMs: Int64, untilMs: Int64) async throws -> AccountBatch {
        guard sinceMs >= 0, sinceMs <= untilMs else { throw FetchError.badResponse("Invalid date window") }

        async let meJSON = dashboardPost("GetMe", token: token, body: [:])
        async let teamsJSON = dashboardPost("GetTeams", token: token, body: [:])
        let (me, teams) = try await (meJSON, teamsJSON)

        guard let userId = positiveInt64(me["userId"]) else { throw FetchError.badResponse("Invalid account user") }
        let jwtKey = accountKey(fromJWT: token)
        let authIdKey = (me["authId"] as? String).flatMap { $0.isEmpty ? nil : sha256Hex($0) }
        guard let accountKey = jwtKey ?? authIdKey else { throw FetchError.invalidAuth }

        var teamIds: [Int64] = []
        var seenTeams = Set<Int64>()
        if let rawTeams = teams["teams"] as? [Any] {
            for item in rawTeams {
                guard let obj = item as? [String: Any], let tid = positiveInt64(obj["id"]) else {
                    throw FetchError.badResponse("Invalid account teams")
                }
                if seenTeams.insert(tid).inserted { teamIds.append(tid) }
            }
        }

        let scopes: [Int64?] = [nil] + teamIds.map { Optional($0) }
        var allRecords: [UsageRecord] = []
        for teamId in scopes {
            let scopeRecords = try await fetchScope(
                token: token,
                accountKey: accountKey,
                teamId: teamId,
                userId: userId,
                sinceMs: sinceMs,
                untilMs: untilMs
            )
            allRecords.append(contentsOf: scopeRecords)
        }
        return AccountBatch(accountKey: accountKey, records: allRecords)
    }

    private static func fetchScope(
        token: String,
        accountKey: String,
        teamId: Int64?,
        userId: Int64,
        sinceMs: Int64,
        untilMs: Int64
    ) async throws -> [UsageRecord] {
        var pages: [[[String: Any]]] = []
        var expectedTotal: Int?
        var page = 1

        while true {
            let maxPages = expectedTotal.map { Int(ceil(Double($0) / Double(pageSize))) * 2 + 1 } ?? 1000
            if page > maxPages { throw FetchError.badResponse("Account usage page limit exceeded") }

            var body: [String: Any] = [
                "page": page,
                "pageSize": pageSize,
                "startDate": String(sinceMs),
                "endDate": String(untilMs),
            ]
            if let teamId {
                body["teamId"] = teamId
                body["userId"] = userId
            }

            let resp = try await dashboardPost("GetFilteredUsageEvents", token: token, body: body)
            let keys = Set(resp.keys)
            let countRaw: Any? = keys.isEmpty ? 0 : resp["totalUsageEventsCount"]
            let eventsRaw: Any? = (keys.isEmpty || (keys.count == 1 && keys.contains("totalUsageEventsCount")))
                ? []
                : resp["usageEventsDisplay"]

            if let countRaw, !(countRaw is NSNull) {
                guard let count = nonNegativeInt(countRaw) else {
                    throw FetchError.badResponse("Inconsistent account usage total")
                }
                if let prev = expectedTotal, prev != count {
                    throw FetchError.badResponse("Inconsistent account usage total")
                }
                expectedTotal = count
            }
            guard let rawArray = eventsRaw as? [Any], rawArray.count <= pageSize else {
                throw FetchError.badResponse("Inconsistent account usage page")
            }
            let events = rawArray.map { ($0 as? [String: Any]) ?? [:] }
            pages.append(events)
            if events.count < pageSize { break }
            page += 1
        }

        return try parseScopePages(
            pages: pages,
            totalCount: expectedTotal,
            accountKey: accountKey,
            teamId: teamId,
            sinceMs: sinceMs,
            untilMs: untilMs
        )
    }

    /// Parses paginated `GetFilteredUsageEvents` responses for one scope, resolving page-boundary overlaps
    /// and assigning deterministic T3-compatible `dedupeKey`s.
    static func parseScopePages(
        pages: [[[String: Any]]],
        totalCount: Int?,
        accountKey: String,
        teamId: Int64?,
        sinceMs: Int64,
        untilMs: Int64
    ) throws -> [UsageRecord] {
        struct PageSlice { let start: Int; let end: Int; let overlap: Int }

        var parsed: [UsageRecord?] = []
        var slices: [PageSlice] = []
        var prevEvents: [[String: Any]] = []
        var prevCanonical: [String] = []

        for events in pages {
            let start = parsed.count
            let overlap: Int
            if prevEvents.isEmpty || events.isEmpty {
                overlap = 0
                prevCanonical = events.map(canonicalJSON)
            } else {
                let firstTs = events[0]["timestamp"]
                let needsCheck: Bool
                if let tsStr = firstTs as? String {
                    needsCheck = prevEvents.contains { ($0["timestamp"] as? String) == tsStr }
                } else if let tsNum = finiteDouble(firstTs) {
                    needsCheck = prevEvents.contains { finiteDouble($0["timestamp"]) == tsNum }
                } else {
                    needsCheck = true
                }
                let currCanonical = events.map(canonicalJSON)
                overlap = needsCheck ? boundaryOverlap(prev: prevCanonical, curr: currCanonical) : 0
                prevCanonical = currCanonical
            }
            prevEvents = events

            for ev in events {
                guard let tuRaw = ev["tokenUsage"], !(tuRaw is NSNull) else {
                    parsed.append(nil)
                    continue
                }
                let tu = (tuRaw as? [String: Any]) ?? [:]
                for key in ["inputTokens", "outputTokens", "cacheReadTokens", "cacheWriteTokens", "totalCents"] {
                    if let v = tu[key], !(v is NSNull) {
                        guard let d = finiteDouble(v), d >= 0 else {
                            throw FetchError.badResponse("Invalid account usage totals")
                        }
                    }
                }
                guard let tsDouble = parseTimestampDouble(ev["timestamp"]),
                      abs(tsDouble) <= 1e15,
                      let model = ev["model"] as? String, !model.isEmpty
                else {
                    throw FetchError.badResponse("Invalid account usage event")
                }
                let tsMs = Int64(tsDouble)
                if tsMs < sinceMs || tsMs > untilMs {
                    parsed.append(nil)
                    continue
                }
                let totals = TokenTotals(
                    uncached: positiveTruncInt64(tu["inputTokens"]),
                    cached: positiveTruncInt64(tu["cacheReadTokens"]),
                    cacheCreation: positiveTruncInt64(tu["cacheWriteTokens"]),
                    output: positiveTruncInt64(tu["outputTokens"]),
                    reasoning: 0
                )
                let reportedCost = finiteDouble(tu["totalCents"]).map { $0 / 100.0 }
                let sessionId = (ev["conversationId"] as? String) ?? ""
                let identHash = sha256Hex(
                    billedEventIdentity(
                        teamId: teamId,
                        tsMs: tsMs,
                        model: model,
                        sessionId: sessionId,
                        totals: totals,
                        reportedCost: reportedCost
                    )
                )
                parsed.append(
                    UsageRecord(
                        provider: "cursor",
                        tsMs: tsMs,
                        model: model,
                        rateModel: rateModel(for: model),
                        sessionId: sessionId,
                        project: nil,
                        totals: totals,
                        reportedCost: reportedCost,
                        speed: .standard,
                        dedupeKey: identHash,
                        tierTurn: nil
                    )
                )
            }
            slices.append(PageSlice(start: start, end: parsed.count, overlap: overlap))
        }

        let totalSeen = parsed.count
        if let totalCount, totalSeen < totalCount {
            throw FetchError.badResponse("Incomplete account usage pages")
        }
        var extra = totalCount.map { totalSeen - $0 } ?? 0
        var occurrences: [String: Int] = [:]
        var records: [UsageRecord] = []

        for slice in slices {
            let skip = min(extra, slice.overlap)
            extra -= skip
            for i in (slice.start + skip)..<slice.end {
                guard let r = parsed[i], let identHash = r.dedupeKey else { continue }
                let occ = occurrences[identHash] ?? 0
                occurrences[identHash] = occ + 1
                let finalKey = "cursor-account:\(accountKey):\(identHash):\(occ)"
                records.append(
                    UsageRecord(
                        provider: r.provider,
                        tsMs: r.tsMs,
                        model: r.model,
                        rateModel: r.rateModel,
                        sessionId: r.sessionId,
                        project: r.project,
                        totals: r.totals,
                        reportedCost: r.reportedCost,
                        speed: r.speed,
                        dedupeKey: finalKey,
                        tierTurn: nil
                    )
                )
            }
        }
        if extra != 0 {
            throw FetchError.badResponse("Inconsistent account usage boundaries")
        }
        return records
    }

    private static func dashboardPost(_ method: String, token: String, body: [String: Any]) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: "\(baseURL)/aiserver.v1.DashboardService/\(method)")!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (status, data) = try await httpData(req)
        if status == 401 || status == 403 { throw FetchError.tokenExpired }
        guard (200..<300).contains(status) else { throw FetchError.http(status) }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw FetchError.badResponse("Invalid JSON object")
        }
        if json["code"] as? String == "unauthenticated" { throw FetchError.tokenExpired }
        if json["error"] != nil || json["message"] != nil || json["code"] != nil {
            throw FetchError.badResponse("Error response from \(method)")
        }
        return json
    }

    // MARK: - T3 Cursor account cache v2

    /// Decodes T3 Code's `usage-cursor-account-cache-v2.json` (mirrors `decodeCursorAccountCaches`).
    static func parseT3AccountCache(path: String) throws -> [AccountBatch] {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        return parseT3AccountCache(data: data)
    }

    static func parseT3AccountCache(data: Data) -> [AccountBatch] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              finiteDouble(root["version"]) == 2,
              let strings = root["strings"] as? [String],
              let accounts = root["accounts"] as? [String: Any]
        else { return [] }

        var out: [AccountBatch] = []
        for key in accounts.keys.sorted() {
            guard let acc = accounts[key] as? [String: Any],
                  let accountKey = acc["accountKey"] as? String, !accountKey.isEmpty,
                  finiteDouble(acc["sinceMs"]) != nil,
                  finiteDouble(acc["untilMs"]) != nil,
                  finiteDouble(acc["fetchedAtMs"]) != nil,
                  let rawRecords = acc["records"] as? [Any]
            else { continue }

            var records: [UsageRecord] = []
            records.reserveCapacity(rawRecords.count)
            var valid = true
            for entry in rawRecords {
                guard let r = entry as? [Any], r.count >= 9,
                      let ts = finiteInt64(r[0]),
                      let mi = nonNegativeInt(r[1]), mi < strings.count,
                      let si = nonNegativeInt(r[2]), si < strings.count,
                      let uncached = finiteInt64(r[3]),
                      let cached = finiteInt64(r[4]),
                      let cacheCreation = finiteInt64(r[5]),
                      let output = finiteInt64(r[6])
                else { valid = false; break }

                let reportedCost: Double?
                if r[7] is NSNull {
                    reportedCost = nil
                } else if let c = finiteDouble(r[7]) {
                    reportedCost = c
                } else {
                    valid = false; break
                }

                let dedupeKey: String?
                if r[8] is NSNull {
                    dedupeKey = nil
                } else if let dk = r[8] as? String {
                    dedupeKey = dk
                } else {
                    valid = false; break
                }

                let model = strings[mi]
                let sessionId = strings[si]
                records.append(
                    UsageRecord(
                        provider: "cursor",
                        tsMs: ts,
                        model: model,
                        rateModel: rateModel(for: model),
                        sessionId: sessionId,
                        project: nil,
                        totals: TokenTotals(
                            uncached: uncached,
                            cached: cached,
                            cacheCreation: cacheCreation,
                            output: output,
                            reasoning: 0
                        ),
                        reportedCost: reportedCost,
                        speed: .standard,
                        dedupeKey: dedupeKey,
                        tierTurn: nil
                    )
                )
            }
            if valid {
                out.append(AccountBatch(accountKey: accountKey, records: records))
            }
        }
        return out
    }

    // MARK: - Helpers

    private static func finiteDouble(_ v: Any?) -> Double? {
        guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        let d = n.doubleValue
        return d.isFinite ? d : nil
    }

    private static func finiteInt64(_ v: Any?) -> Int64? {
        guard let d = finiteDouble(v), abs(d) <= 1e15 else { return nil }
        return Int64(d)
    }

    private static func positiveInt64(_ v: Any?) -> Int64? {
        guard let d = finiteDouble(v), d > 0, d == d.rounded(), d <= 1e15 else { return nil }
        return Int64(d)
    }

    private static func nonNegativeInt(_ v: Any?) -> Int? {
        guard let d = finiteDouble(v), d >= 0, d == d.rounded(), d <= 1e15 else { return nil }
        return Int(d)
    }

    private static func positiveTruncInt64(_ v: Any?) -> Int64 {
        guard let d = finiteDouble(v), d > 0, d <= 1e15 else { return 0 }
        return Int64(d.rounded(.towardZero))
    }

    private static func parseTimestampDouble(_ v: Any?) -> Double? {
        if let s = v as? String {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let d = Double(trimmed), d.isFinite else { return nil }
            return d
        }
        return finiteDouble(v)
    }

    private static func jsonString(_ s: String) -> String {
        var out = "\""
        for scalar in s.unicodeScalars {
            switch scalar.value {
            case 0x22: out += "\\\""
            case 0x5C: out += "\\\\"
            case 0x08: out += "\\b"
            case 0x0C: out += "\\f"
            case 0x0A: out += "\\n"
            case 0x0D: out += "\\r"
            case 0x09: out += "\\t"
            case 0x00..<0x20: out += String(format: "\\u%04x", scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        out += "\""
        return out
    }

    private static func jsonNullableNumber(_ v: Double?) -> String {
        guard let v, v.isFinite else { return "null" }
        if abs(v) <= 1e15, v.rounded(.towardZero) == v {
            return String(Int64(v))
        }
        return String(v)
    }
}
