import Foundation

// Ports of T3 Code's usage readers (`claudeUsageReader.ts`, `codexUsage.ts`, `usageScanCache.ts`).
// Per-record tokens, speed and reported cost must stay identical to T3's; `Burn --verify-t3` checks that.

enum Speed: String, Sendable {
    case standard, fast, ultrafast
    /// Index used by T3's scan cache.
    static let cacheOrder: [Speed] = [.standard, .fast, .ultrafast]
}

struct TokenTotals: Sendable, Equatable {
    var uncached: Int64 = 0, cached: Int64 = 0, cacheCreation: Int64 = 0, cacheCreation1h: Int64 = 0, output: Int64 = 0, reasoning: Int64 = 0
    /// Reasoning is already inside output and cacheCreation1h inside cacheCreation, so neither is added again.
    var total: Int64 { uncached + cached + cacheCreation + output }
}

/// One parsed usage record, before pricing. Same shape as T3's `UsageRecord`.
struct UsageRecord: Sendable {
    let provider: String
    let tsMs: Int64
    let model: String
    let rateModel: String?
    let sessionId: String
    let project: String?
    let totals: TokenTotals
    let reportedCost: Double?
    var speed: Speed
    let dedupeKey: String?
    /// Codex turn whose service tier is unknown (resolved later from T3's database).
    let tierTurn: String?
}

/// One usage record, ready to be written to the store.
struct UsageRow: Sendable {
    let id, provider: String
    let model: String
    let tsMs: Int64
    let ts, day: String
    let session, project: String?
    let totals: TokenTotals
    let speed: Speed
    let reportedCost: Double?
    let rateModel, tierTurn: String?
    let cost: Double
    let origin, source: String

    init(record r: UsageRecord, id: String, project: String?, origin: String, source: String, rates: ModelRates) {
        self.id = id; provider = r.provider; model = r.model; tsMs = r.tsMs
        session = r.sessionId.isEmpty ? nil : r.sessionId
        self.project = r.project ?? project
        totals = r.totals; speed = r.speed; reportedCost = r.reportedCost
        rateModel = r.rateModel; tierTurn = r.tierTurn
        self.origin = origin; self.source = source
        cost = rates.cost(model: r.model, rateModel: r.rateModel, speed: r.speed, uncached: r.totals.uncached,
                          cached: r.totals.cached, cacheCreation: r.totals.cacheCreation,
                          cacheCreation1h: r.totals.cacheCreation1h, output: r.totals.output,
                          reported: r.reportedCost)
        // Local time, like the reference importer.
        var t = time_t(tsMs / 1000)
        var tmv = tm()
        localtime_r(&t, &tmv)
        var buf = [CChar](repeating: 0, count: 32)
        let n = strftime(&buf, 32, "%Y-%m-%dT%H:%M:%S", &tmv)
        let s = String(decoding: buf[..<n].map { UInt8(bitPattern: $0) }, as: UTF8.self)
        ts = s
        day = String(s.prefix(10))
    }
}

/// ISO-8601 (`2026-01-02T03:04:05.678Z` or with an offset) to epoch ms, like `Date.parse` (extra fraction digits truncate).
func isoToMs(_ str: String) -> Int64? {
    let b = Array(str.utf8)
    guard b.count >= 19 else { return nil }
    func n(_ r: Range<Int>) -> Int? {
        var v = 0
        for i in r { guard b[i] >= 48, b[i] <= 57 else { return nil }; v = v * 10 + Int(b[i] - 48) }
        return v
    }
    guard let y = n(0..<4), let mo = n(5..<7), let d = n(8..<10), let h = n(11..<13),
          let mi = n(14..<16), let s = n(17..<19) else { return nil }
    var i = 19
    var millis = 0
    if i < b.count, b[i] == 46 {
        i += 1
        var digits = 0
        while i < b.count, b[i] >= 48, b[i] <= 57 {
            if digits < 3 { millis = millis * 10 + Int(b[i] - 48); digits += 1 }
            i += 1
        }
        while digits < 3 { millis *= 10; digits += 1 }
    }
    var offset = 0
    if i < b.count, b[i] == 43 || b[i] == 45, let oh = n((i + 1)..<min(i + 3, b.count)) {
        let om = i + 6 <= b.count ? (n((i + 4)..<(i + 6)) ?? 0) : 0
        offset = (oh * 3600 + om * 60) * (b[i] == 45 ? -1 : 1)
    }
    var t = tm()
    (t.tm_year, t.tm_mon, t.tm_mday, t.tm_hour, t.tm_min, t.tm_sec) = (Int32(y - 1900), Int32(mo - 1), Int32(d), Int32(h), Int32(mi), Int32(s))
    let secs = Int64(timegm(&t)) - Int64(offset)
    return secs * 1000 + Int64(millis)
}

// MARK: - JSON helpers

/// JSON number (not a boolean), finite.
private func num(_ v: Any?) -> Double? {
    guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
    let d = n.doubleValue
    return d.isFinite ? d : nil
}
/// Largest magnitude converted to an integer; anything beyond is treated as invalid (practically impossible in real
/// logs, and `Int64(_:)` traps on out-of-range doubles).
private let maxInteger = 1e15
private func toInt64(_ d: Double) -> Int64? { abs(d) <= maxInteger ? Int64(d) : nil }
private func toInt(_ d: Double) -> Int? { abs(d) <= maxInteger ? Int(d) : nil }
private func int(_ v: Any?) -> Int64 { num(v).flatMap(toInt64) ?? 0 }
private func str(_ v: Any?) -> String? { v as? String }
private func timestamp(_ v: Any?) -> Int64? { (v as? String).flatMap(isoToMs) }

/// Streams a JSONL file in fixed-size chunks and calls `body` with the JSON object of every matching line.
/// Bounds peak memory on large transcripts and drains ObjC autorelease objects per parsed line.
private func scanFile(path: String, needles: [String], _ body: ([String: Any]) -> Void) throws {
    let fd = open(path, O_RDONLY)
    guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    defer { close(fd) }
    _ = fcntl(fd, F_RDAHEAD, 1)

    let pats = needles.map { Array($0.utf8) }
    let chunkSize = 256 * 1024
    var chunk = [UInt8](repeating: 0, count: chunkSize)
    var carry: [UInt8] = []

    func processLine(_ ptr: UnsafeRawPointer, _ len: Int) {
        guard len > 2, pats.contains(where: { memmem(ptr, len, $0, $0.count) != nil }) else { return }
        autoreleasepool {
            let line = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: ptr), count: len, deallocator: .none)
            if let d = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] { body(d) }
        }
    }

    while true {
        let n = chunk.withUnsafeMutableBytes { buf in
            Darwin.read(fd, buf.baseAddress, chunkSize)
        }
        if n < 0 {
            if errno == EINTR { continue }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        if n == 0 { break }

        chunk.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var pos = 0
            if !carry.isEmpty {
                if let nl = memchr(base, 10, n) {
                    let prefixLen = base.distance(to: UnsafeRawPointer(nl))
                    carry.append(contentsOf: raw.prefix(prefixLen))
                    carry.withUnsafeBytes { cRaw in
                        if let cBase = cRaw.baseAddress { processLine(cBase, cRaw.count) }
                    }
                    carry.removeAll(keepingCapacity: carry.capacity <= chunkSize)
                    pos = prefixLen + 1
                } else {
                    carry.append(contentsOf: raw.prefix(n))
                    return
                }
            }
            while pos < n {
                let p = base + pos
                if let nl = memchr(p, 10, n - pos) {
                    let end = base.distance(to: UnsafeRawPointer(nl))
                    processLine(p, end - pos)
                    pos = end + 1
                } else {
                    carry.append(contentsOf: raw[pos..<n])
                    break
                }
            }
        }
    }
    if !carry.isEmpty {
        carry.withUnsafeBytes { cRaw in
            if let cBase = cRaw.baseAddress { processLine(cBase, cRaw.count) }
        }
    }
}

private func readFile(_ path: String) throws -> Data {
    try Data(contentsOf: URL(fileURLWithPath: path), options: [.mappedIfSafe])
}

// MARK: - Claude

/// T3's `tokenCount`: positive finite numbers, truncated.
private func tokenCount(_ v: Any?) -> Int64 {
    guard let d = num(v), d > 0, let n = toInt64(d.rounded(.towardZero)) else { return 0 }
    return n
}

private func cacheCreation1h(_ u: [String: Any]) -> Int64 {
    guard let cc = u["cache_creation"] as? [String: Any] else { return 0 }
    return tokenCount(cc["ephemeral_1h_input_tokens"])
}

private func claudeRecords(_ d: [String: Any]) -> [UsageRecord] {
    guard d["type"] as? String == "assistant", let msg = d["message"] as? [String: Any],
          let u = msg["usage"] as? [String: Any], let ms = timestamp(d["timestamp"]),
          let model = str(msg["model"]), !model.isEmpty, model != "<synthetic>" else { return [] }
    let mid = str(msg["id"]), rid = str(d["requestId"])
    let key = mid == nil && rid == nil ? nil : "\(mid ?? ""):\(rid ?? "")"
    let sessionId = str(d["sessionId"]) ?? ""
    let project = str(d["cwd"])
    let speed: Speed = str(u["speed"]) == "fast" ? .fast : .standard
    var out = [UsageRecord(
        provider: "claude", tsMs: ms, model: model, rateModel: nil, sessionId: sessionId,
        project: project,
        totals: TokenTotals(uncached: tokenCount(u["input_tokens"]), cached: tokenCount(u["cache_read_input_tokens"]),
                            cacheCreation: tokenCount(u["cache_creation_input_tokens"]),
                            cacheCreation1h: cacheCreation1h(u),
                            output: tokenCount(u["output_tokens"]), reasoning: 0),
        reportedCost: num(d["costUSD"]), speed: speed,
        dedupeKey: key, tierTurn: nil)]
    if let iterations = u["iterations"] as? [Any] {
        for (idx, item) in iterations.enumerated() {
            guard let iter = item as? [String: Any], str(iter["type"]) == "advisor_message",
                  let iterModel = str(iter["model"]), !iterModel.isEmpty, iterModel != "<synthetic>" else { continue }
            out.append(UsageRecord(
                provider: "claude", tsMs: ms, model: iterModel, rateModel: nil, sessionId: sessionId,
                project: project,
                totals: TokenTotals(uncached: tokenCount(iter["input_tokens"]),
                                    cached: tokenCount(iter["cache_read_input_tokens"]),
                                    cacheCreation: tokenCount(iter["cache_creation_input_tokens"]),
                                    cacheCreation1h: cacheCreation1h(iter),
                                    output: tokenCount(iter["output_tokens"]), reasoning: 0),
                reportedCost: nil, speed: speed,
                dedupeKey: key.map { "\($0):advisor:\(idx)" }, tierTurn: nil))
        }
    }
    return out
}

/// Records of one Claude transcript, in file order, repeats of a `dedupeKey` merged by max token counts (like T3's `mergeUsageCopies`).
func parseClaudeRecords(path: String) throws -> [UsageRecord] {
    var out: [UsageRecord] = []
    try scanFile(path: path, needles: ["\"usage\""]) { d in
        out.append(contentsOf: claudeRecords(d))
    }
    return dedupeWithinFile(out)
}

/// Merges duplicate Claude streaming copies sharing a `dedupeKey`, keeping first metadata and max token / cost values.
func dedupeWithinFile(_ records: [UsageRecord]) -> [UsageRecord] {
    var indexByKey: [String: Int] = [:]
    var out: [UsageRecord] = []
    out.reserveCapacity(records.count)
    for r in records {
        guard let k = r.dedupeKey else { out.append(r); continue }
        if let idx = indexByKey[k] {
            let cur = out[idx]
            let a = cur.totals, b = r.totals
            let mergedTotals = TokenTotals(
                uncached: max(a.uncached, b.uncached),
                cached: max(a.cached, b.cached),
                cacheCreation: max(a.cacheCreation, b.cacheCreation),
                cacheCreation1h: max(a.cacheCreation1h, b.cacheCreation1h),
                output: max(a.output, b.output),
                reasoning: max(a.reasoning, b.reasoning))
            let mergedCost: Double? = switch (cur.reportedCost, r.reportedCost) {
            case let (x?, y?): max(x, y)
            case let (x?, nil): x
            case let (nil, y?): y
            case (nil, nil): nil
            }
            out[idx] = UsageRecord(
                provider: cur.provider, tsMs: cur.tsMs, model: cur.model, rateModel: cur.rateModel,
                sessionId: cur.sessionId, project: cur.project, totals: mergedTotals,
                reportedCost: mergedCost, speed: cur.speed, dedupeKey: cur.dedupeKey, tierTurn: cur.tierTurn)
        } else {
            indexByKey[k] = out.count
            out.append(r)
        }
    }
    return out
}

// MARK: - Codex

private struct CodexUsage: Equatable {
    var input, cached, cacheWrite, output, reasoning, total: Int64

    var isValid: Bool {
        cached + cacheWrite <= input && reasoning <= output && total >= input + output
    }

    /// `readCodexTokenUsage`.
    static func read(_ value: Any?) -> CodexUsage? {
        guard let raw = value as? [String: Any] else { return nil }
        func field(_ k: String) -> Int64?? {
            guard let v = raw[k] else { return .some(nil) }       // missing -> default
            guard let d = num(v), d >= 0, d == d.rounded(), let n = toInt64(d) else { return nil }  // present but invalid
            return .some(n)
        }
        guard let i = num(raw["input_tokens"]), let o = num(raw["output_tokens"]),
              i >= 0, o >= 0, i == i.rounded(), o == o.rounded(), i <= maxInteger, o <= maxInteger,
              let c = field("cached_input_tokens"), let w = field("cache_write_input_tokens"),
              let r = field("reasoning_output_tokens"), let t = field("total_tokens") else { return nil }
        let u = CodexUsage(input: Int64(i), cached: c ?? 0, cacheWrite: w ?? 0, output: Int64(o), reasoning: r ?? 0,
                           total: t ?? Int64(i) + Int64(o))
        return u.isValid ? u : nil
    }

    /// `advanceCodexUsage`.
    static func advance(_ prev: CodexUsage?, _ last: CodexUsage) -> CodexUsage? {
        let u = CodexUsage(input: (prev?.input ?? 0) + last.input, cached: (prev?.cached ?? 0) + last.cached,
                           cacheWrite: (prev?.cacheWrite ?? 0) + last.cacheWrite, output: (prev?.output ?? 0) + last.output,
                           reasoning: (prev?.reasoning ?? 0) + last.reasoning, total: (prev?.total ?? 0) + last.total)
        return u.isValid ? u : nil
    }
}

private struct CodexScanState {
    var model = "", speed = Speed.standard, sessionId = "", modelProvider = "", turnId = ""
    var project: String?
    var lastSignature: CodexUsage?
    var lastCumulative: CodexUsage?
    var sawSessionMeta = false, sawThreadSettings = false, suppressingForkCopies = false
    var forkCopyAnchorMs: Int64 = 0
}

private let forkCopyMaxGapMs: Int64 = 1000

private func isForkedSessionMeta(_ p: [String: Any]) -> Bool {
    if p["forked_from_id"] is String { return true }
    return ((p["source"] as? [String: Any])?["subagent"] as? [String: Any])
        .flatMap { $0["thread_spawn"] as? [String: Any] }?["parent_thread_id"] is String
}

private func codexSpeed(_ tier: Any?) -> Speed {
    switch tier as? String {
    case "priority", "fast": .fast
    case "ultrafast": .ultrafast
    default: .standard
    }
}

/// `parseCodexRecord`: one line of a Codex rollout, updating `state`.
private func codexRecord(_ rec: [String: Any], _ s: inout CodexScanState) -> UsageRecord? {
    guard let payload = rec["payload"] as? [String: Any] else { return nil }
    let payloadType = payload["type"] as? String
    let type = rec["type"] as? String
    if type == "session_meta" {
        if s.sawSessionMeta { return nil }
        s.sawSessionMeta = true
        let idv: Any? = (payload["id"] == nil || payload["id"] is NSNull) ? payload["session_id"] : payload["id"]
        if let id = idv as? String { s.sessionId = id }
        s.project = str(payload["cwd"])
        if let mp = payload["model_provider"] as? String { s.modelProvider = mp }
        if let ms = timestamp(rec["timestamp"]), isForkedSessionMeta(payload) {
            s.suppressingForkCopies = true
            s.forkCopyAnchorMs = ms
        }
        return nil
    }
    if type == "turn_context" {
        if let m = payload["model"] as? String { s.model = m }
        if let t = payload["turn_id"] as? String, let m = payload["model"] as? String, !m.isEmpty { s.turnId = t } else { s.turnId = "" }
        return nil
    }
    if payloadType == "thread_settings_applied" {
        s.sawThreadSettings = true
        if let settings = payload["thread_settings"] as? [String: Any] { s.speed = codexSpeed(settings["service_tier"]) }
        return nil
    }
    guard payloadType == "token_count", let info = payload["info"] as? [String: Any],
          let ts = timestamp(rec["timestamp"]), !s.model.isEmpty else { return nil }
    let last = CodexUsage.read(info["last_token_usage"])
    let rawCum = info["total_token_usage"]
    let hasCum = rawCum != nil && !(rawCum is NSNull)
    let cum = hasCum ? CodexUsage.read(rawCum) : nil

    if s.suppressingForkCopies {
        if ts - s.forkCopyAnchorMs < forkCopyMaxGapMs {
            s.forkCopyAnchorMs = ts
            if let cum { s.lastCumulative = cum }
            else if !hasCum, let last, last != s.lastSignature { s.lastCumulative = CodexUsage.advance(s.lastCumulative, last) }
            s.lastSignature = last
            return nil
        }
        s.suppressingForkCopies = false
        s.lastSignature = nil
    }
    let previous = s.lastCumulative
    if let cum { s.lastCumulative = cum }
    guard let last, !(hasCum && cum == nil) else { return nil }
    if let cum, last.input + last.output == 0, cum.input + cum.output == 0,
       num(info["model_context_window"]) == Double(cum.total) {
        s.lastSignature = nil
        return nil
    }
    if let cum, let previous, cum == previous { return nil }
    if last.total != last.input + last.output { return nil }
    if let cum {
        let p = previous
        guard cum.input - (p?.input ?? 0) == last.input, cum.cached - (p?.cached ?? 0) == last.cached,
              cum.cacheWrite - (p?.cacheWrite ?? 0) == last.cacheWrite, cum.output - (p?.output ?? 0) == last.output,
              cum.reasoning - (p?.reasoning ?? 0) == last.reasoning, cum.total - (p?.total ?? 0) == last.total
        else { return nil }
    } else {
        if last == s.lastSignature { return nil }
        guard let adv = CodexUsage.advance(previous, last) else { return nil }
        s.lastCumulative = adv
    }
    s.lastSignature = last
    let totals = TokenTotals(uncached: last.input - last.cached - last.cacheWrite, cached: last.cached,
                             cacheCreation: last.cacheWrite, output: last.output, reasoning: last.reasoning)
    if totals.total == 0 { return nil }
    let unresolved = !s.sawThreadSettings && s.modelProvider == "openai" && !s.sessionId.isEmpty && !s.turnId.isEmpty
    return UsageRecord(provider: "codex", tsMs: ts, model: s.model, rateModel: nil, sessionId: s.sessionId,
                       project: s.project, totals: totals, reportedCost: nil, speed: s.speed, dedupeKey: nil,
                       tierTurn: unresolved ? s.turnId : nil)
}

func parseCodexRecords(path: String) throws -> [UsageRecord] {
    var state = CodexScanState()
    var out: [UsageRecord] = []
    try scanFile(path: path, needles: ["\"token_count\"", "\"turn_context\"", "\"thread_settings_applied\"", "\"session_meta\""]) { d in
        if let r = codexRecord(d, &state) { out.append(r) }
    }
    return out
}

// MARK: - Row identity

/// Store ids that reproduce T3's dedupe: Claude by `messageId:requestId`; Codex sessions shared between files by
/// (session, timestamp, model, totals) plus the occurrence within the file. Records T3 never dedupes get a unique id.
func makeRows(_ records: [UsageRecord], path: String, origin: String, project: String?, rates: ModelRates) -> [UsageRow] {
    var occurrences: [String: Int] = [:]
    var rows: [UsageRow] = []
    rows.reserveCapacity(records.count)
    for (i, r) in records.enumerated() {
        let id: String
        if r.provider == "codex" {
            if r.sessionId.isEmpty { id = "codex:\(path)#\(i)" }
            else {
                let t = r.totals
                let key = "codex:\(r.sessionId):\(r.tsMs):\(r.model):\(t.uncached):\(t.cached):\(t.cacheCreation):\(t.output):\(t.reasoning)"
                let n = (occurrences[key] ?? 0) + 1
                occurrences[key] = n
                id = "\(key)#\(n)"
            }
        } else {
            id = r.dedupeKey ?? "\(r.provider):\(path)#\(i)"
        }
        rows.append(UsageRow(record: r, id: id, project: project, origin: origin, source: path, rates: rates))
    }
    return rows
}

// MARK: - T3 scan cache

/// One transcript's records as T3 saved them.
struct T3CacheFile: Sendable {
    let path: String
    let provider: String
    let size: Int64
    let records: [UsageRecord]
}

/// Cache format version from a file name (`usage-scan-cache-v7.json` -> 7, unversioned -> 0).
func t3CacheVersion(_ name: String) -> Int {
    guard let r = name.range(of: "-v"), let end = name.range(of: ".json") else { return 0 }
    return Int(name[r.upperBound..<end.lowerBound]) ?? 0
}

/// Highest T3 Code scan-cache schema version supported by `parseT3Cache`.
let maxT3CacheVersion = 19

/// Decodes T3's usage-scan-cache*.json (`decodeScanCache`). Entries that fail validation are skipped, like T3 does.
/// Pass `excluding` to skip transcripts already present on disk before decoding their record arrays.
func parseT3Cache(path: String, excluding: Set<String> = []) throws -> [T3CacheFile] {
    try autoreleasepool {
        guard let d = try JSONSerialization.jsonObject(with: readFile(path)) as? [String: Any],
              let version = num(d["version"]), version >= 4, version <= Double(maxT3CacheVersion),
              let models = d["models"] as? [String], let sessions = d["sessions"] as? [String],
              let files = d["files"] as? [String: Any] else { return [] }

        func decode(_ rows: [Any], _ provider: String, _ src: String) -> [UsageRecord]? {
            var out: [UsageRecord] = []
            out.reserveCapacity(rows.count)
            let project = provider == "claude" ? URL(fileURLWithPath: src).deletingLastPathComponent().lastPathComponent : nil
            for case let r as [Any] in rows {
                // [ts_ms, model, session, uncached, cached, cacheCreation, output, reasoning, dedupeKey, reportedCost, speed, rateModel, tierTurn?, cacheCreation1h?]
                guard r.count >= 11, let ts = num(r[0]).flatMap(toInt64), let mi = num(r[1]).flatMap(toInt), mi >= 0, mi < models.count,
                      let u = num(r[3]).flatMap(toInt64), let c = num(r[4]).flatMap(toInt64), let w = num(r[5]).flatMap(toInt64),
                      let o = num(r[6]).flatMap(toInt64), let re = num(r[7]).flatMap(toInt64),
                      let si = num(r[10]).flatMap(toInt), si >= 0, si < Speed.cacheOrder.count else { return nil }
                var rateModel: String?
                if r.count > 11, !(r[11] is NSNull), r[11] as? NSNumber != nil {
                    guard let ri = num(r[11]).flatMap(toInt), ri >= 0, ri < models.count else { return nil }
                    rateModel = models[ri]
                }
                var tier: String?
                if version >= 7, r.count > 12, !(r[12] is NSNull) {
                    guard let t = r[12] as? String else { return nil }
                    tier = t
                }
                var cache1h: Int64 = 0
                if r.count > 13, !(r[13] is NSNull) {
                    guard let d = num(r[13]), let n = toInt64(d.rounded(.towardZero)) else { return nil }
                    cache1h = max(0, n)
                }
                let model = models[mi]
                if provider == "claude" && model == "<synthetic>" { continue }
                let sess = num(r[2]).flatMap(toInt).flatMap { $0 >= 0 && $0 < sessions.count ? sessions[$0] : nil } ?? ""
                out.append(UsageRecord(
                    provider: provider, tsMs: ts, model: model, rateModel: rateModel, sessionId: sess,
                    project: project,
                    totals: TokenTotals(uncached: u, cached: c, cacheCreation: w, cacheCreation1h: cache1h, output: o, reasoning: re),
                    reportedCost: num(r[9]), speed: Speed.cacheOrder[si],
                    dedupeKey: r[8] as? String, tierTurn: tier))
            }
            return out
        }

        var out: [T3CacheFile] = []
        for (src, e) in files {
            guard !excluding.contains(src) else { continue }
            guard let entry = e as? [String: Any], let provider = str(entry["p"]),
                  provider == "claude" || provider == "codex" || provider == "antigravity",
                  num(entry["s"]) != nil, num(entry["m"]) != nil,
                  let r = entry["r"] as? [Any], let t = entry["t"] as? [Any],
                  let rec = decode(r, provider, src), let tail = decode(t, provider, src) else { continue }
            // `records` and `tailRecords` are deduped with one shared set.
            let merged = provider == "claude" ? dedupeWithinFile(rec + tail) : rec + tail
            out.append(T3CacheFile(path: src, provider: provider, size: num(entry["s"]).flatMap(toInt64) ?? -1, records: merged))
        }
        return out.sorted { $0.path < $1.path }
    }
}
