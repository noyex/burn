import CryptoKit
import Foundation

/// Per-token prices of one speed tier.
struct TokenRates: Sendable, Equatable {
    let input, output, cacheRead, cacheCreation, cacheCreation1h: Double

    init(input: Double, output: Double, cacheRead: Double, cacheCreation: Double, cacheCreation1h: Double? = nil) {
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheCreation = cacheCreation
        self.cacheCreation1h = cacheCreation1h ?? cacheCreation
    }

    func scaled(by m: Double) -> TokenRates {
        TokenRates(input: input * m, output: output * m, cacheRead: cacheRead * m,
                   cacheCreation: cacheCreation * m, cacheCreation1h: cacheCreation1h * m)
    }
}

/// Speed tiers of a model (either base context or an above-Nk-tokens context tier).
struct SpeedRates: Sendable, Equatable {
    let standard: TokenRates
    let fast: TokenRates?
    let ultrafast: TokenRates?
}

/// Long-context pricing tier (e.g. `_above_200k_tokens` in LiteLLM).
struct ContextTier: Sendable, Equatable {
    let thresholdTokens: Int64
    let rate: SpeedRates
}

/// Standard rates plus optional fast / ultrafast tiers and long-context tiers of one model.
struct ModelRate: Sendable, Equatable {
    let standard: TokenRates
    let fast: TokenRates?
    let ultrafast: TokenRates?
    let contextTiers: [ContextTier]

    init(standard: TokenRates, fast: TokenRates?, ultrafast: TokenRates?, contextTiers: [ContextTier] = []) {
        self.standard = standard
        self.fast = fast
        self.ultrafast = ultrafast
        self.contextTiers = contextTiers
    }

    func rates(at speed: Speed, promptTokens: Int64 = 0) -> TokenRates {
        let tier = contextTiers.first { promptTokens > $0.thresholdTokens }?.rate
        switch speed {
        case .standard: return tier?.standard ?? standard
        case .fast: return tier?.fast ?? fast ?? tier?.standard ?? standard
        case .ultrafast: return tier?.ultrafast ?? ultrafast ?? tier?.standard ?? standard
        }
    }
}

/// Pricing table. Mirrors T3 Code's `usagePricing.ts` (`parseRateTable`, `resolveRate`, `priceUsage`).
struct ModelRates: Sendable {
    let table: [String: ModelRate]
    /// Per-model price overrides from T3's settings (`usagePriceOverrides`), keyed by trimmed model name.
    let overrides: [String: TokenRates]
    /// Model aliases from T3's settings (`usageModelAliases`), chains already resolved.
    let aliases: [String: String]
    /// Identifies the table, overrides and aliases; a change means stored costs are stale.
    let hash: String

    static let empty = ModelRates(table: [:], overrides: [:], aliases: [:], hash: "empty")
    static let sourceURL = URL(string: "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json")!
    /// T3's own rates file is trusted for this long, then Burn looks for fresher rates.
    private static let t3MaxAge: TimeInterval = 3 * 24 * 3600

    // MARK: Pricing

    /// `priceUsage(...).costUsd`: a provider-reported cost wins; otherwise list price at the record's speed.
    func cost(model: String, rateModel: String?, speed: Speed, uncached: Int64, cached: Int64,
              cacheCreation: Int64, cacheCreation1h: Int64 = 0, output: Int64, reported: Double?) -> Double {
        var model = model
        var rateModel = rateModel
        if let target = aliases[model] { model = target; rateModel = nil }
        let override = overrides[model.trimmingCharacters(in: .whitespacesAndNewlines)]
        let reported = override == nil ? reported.flatMap { $0.isFinite ? $0 : nil } : nil
        let base: ModelRate?
        if let override { base = ModelRate(standard: override, fast: nil, ultrafast: nil) }
        else { base = rateModel.flatMap(resolve) ?? resolve(model) }
        guard let base else { return reported ?? 0 }
        let promptTokens = Self.saturatingAdd(Self.saturatingAdd(uncached, cached), cacheCreation)
        let r = base.rates(at: speed, promptTokens: promptTokens)
        let w1h = min(max(cacheCreation1h, 0), max(cacheCreation, 0))
        let cacheWrite = Double(cacheCreation - w1h) * r.cacheCreation + Double(w1h) * r.cacheCreation1h
        // Same summation order as T3: input + cacheRead + cacheWrite + output.
        let list = Double(uncached) * r.input + Double(cached) * r.cacheRead + cacheWrite + Double(output) * r.output
        let safeList = list.isFinite ? list : 0
        if let reported, safeList <= 0 { return reported }
        return reported ?? safeList
    }

    private static func saturatingAdd(_ a: Int64, _ b: Int64) -> Int64 {
        let (sum, overflow) = a.addingReportingOverflow(b)
        if !overflow { return sum }
        return b >= 0 ? Int64.max : Int64.min
    }

    private static let unpriceable: Set<String> = ["<synthetic>", "synthetic", "opus", "sonnet", "haiku", "fable"]

    /// `resolveRate`: lowercase, drop a `[1m]`-style suffix, refuse bare family names.
    func resolve(_ model: String) -> ModelRate? {
        let key = Self.stripVariantSuffix(Self.normalizeKey(model))
        let bare = Self.bareName(key)
        if bare.isEmpty || Self.unpriceable.contains(bare) { return nil }
        return table[key] ?? Self.builtin[key] ?? Self.builtin[Self.builtinName(bare)]
    }

    /// Anthropic list prices for models LiteLLM doesn't list yet; the table wins once it has them.
    /// Bump `builtinVersion` on every change so stored costs get recomputed.
    static let builtinVersion = "5"
    static let builtin: [String: ModelRate] = {
        func rate(_ input: Double, _ output: Double, cacheRead: Double, fast: Double?) -> ModelRate {
            // Cache writes cost 1.25x input (5 min) and 2x input (1 h).
            let std = TokenRates(input: input / 1e6, output: output / 1e6,
                                 cacheRead: cacheRead / 1e6, cacheCreation: input * 1.25 / 1e6,
                                 cacheCreation1h: input * 2.0 / 1e6)
            return ModelRate(standard: std, fast: fast.map { std.scaled(by: $0) }, ultrafast: nil)
        }
        let fable52 = rate(8, 40, cacheRead: 0.2, fast: 2)
        return [
            "claude-fable-5-2": fable52,
            "claude-mythos-5-2": fable52,
            "claude-opus-5-6": rate(4, 20, cacheRead: 0.2, fast: 2),
            "claude-sonnet-5-6": rate(2, 10, cacheRead: 0.1, fast: nil),
        ]
    }()

    static func normalizeKey(_ model: String) -> String {
        model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func bareName(_ key: String) -> String {
        guard let slash = key.lastIndex(of: "/") else { return key }
        return String(key[key.index(after: slash)...])
    }

    static func bedrockBaseName(_ key: String) -> String {
        key.hasPrefix("anthropic.") ? String(key.dropFirst("anthropic.".count)) : key
    }

    /// Drops a Bedrock vendor and region prefix: `us.anthropic.claude-x` -> `claude-x`.
    private static func builtinName(_ bare: String) -> String {
        bare.range(of: "anthropic.").map { String(bare[$0.upperBound...]) } ?? bare
    }

    static func stripVariantSuffix(_ key: String) -> String {
        guard let b = key.firstIndex(of: "[") else { return key }
        return String(key[..<b])
    }

    // MARK: Parsing

    private static func finite(_ v: Any?) -> Double? {
        guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        let d = n.doubleValue
        return d.isFinite ? d : nil
    }

    /// `readTokenRates`: both input and output are required (unless `fallbackOutput` is supplied);
    /// missing cache rates scale from the standard tier, or fall back to the plain input rate.
    private static func readTokenRates(
        _ e: [String: Any], _ suffix: String, standard: TokenRates? = nil, fallbackOutput: Double? = nil
    ) -> TokenRates? {
        guard let input = finite(e["input_cost_per_token" + suffix]),
              let output = finite(e["output_cost_per_token" + suffix]) ?? fallbackOutput else { return nil }
        func cache(_ name: String, _ std: KeyPath<TokenRates, Double>, fallback: Double) -> Double {
            if let v = finite(e[name + suffix]) { return v }
            if let standard, standard.input > 0 { return standard[keyPath: std] / standard.input * input }
            return fallback
        }
        let cacheCreation = cache("cache_creation_input_token_cost", \.cacheCreation, fallback: input)
        return TokenRates(input: input, output: output,
                          cacheRead: cache("cache_read_input_token_cost", \.cacheRead, fallback: input),
                          cacheCreation: cacheCreation,
                          cacheCreation1h: cache("cache_creation_input_token_cost_above_1hr", \.cacheCreation1h, fallback: cacheCreation))
    }

    private static func readSpeedRates(_ e: [String: Any], standard: TokenRates, prefix: String = "") -> SpeedRates {
        var multiple: Double?
        if let specific = e["provider_specific_entry"] as? [String: Any], let f = finite(specific["fast"]), f > 0 {
            multiple = f
        }
        return SpeedRates(
            standard: standard,
            fast: multiple.map { standard.scaled(by: $0) } ?? readTokenRates(e, prefix + "_priority", standard: standard),
            ultrafast: readTokenRates(e, prefix + "_ultrafast", standard: standard)
        )
    }

    private static func readContextTiers(_ e: [String: Any], standard: TokenRates) -> [ContextTier] {
        var thresholds = Set<Int64>()
        let head = "input_cost_per_token_above_"
        for (key, value) in e where key.hasPrefix(head) {
            guard finite(value) != nil else { continue }
            let rest = key.dropFirst(head.count)
            let digits = rest.prefix { $0.isASCII && $0.isNumber }
            guard !digits.isEmpty, digits.count <= 7 else { continue }
            let tail = rest.dropFirst(digits.count)
            guard tail == "k_tokens" || tail == "k_tokens_priority" || tail == "k_tokens_ultrafast",
                  let k = Int64(digits), k > 0 else { continue }
            thresholds.insert(k)
        }
        return thresholds.sorted(by: >).compactMap { k in
            let suffix = "_above_\(k)k_tokens"
            let tierBase = readTokenRates(e, suffix, standard: standard, fallbackOutput: standard.output)
            let hasExplicitSpeed = readTokenRates(e, suffix + "_priority", standard: standard) != nil
                || readTokenRates(e, suffix + "_ultrafast", standard: standard) != nil
            guard tierBase != nil || hasExplicitSpeed else { return nil }
            let base = tierBase ?? standard
            return ContextTier(thresholdTokens: k * 1000, rate: readSpeedRates(e, standard: base, prefix: suffix))
        }
    }

    private static func mergeSpeedRates(_ a: SpeedRates, _ b: SpeedRates) -> SpeedRates? {
        let fast = a.fast ?? b.fast
        let ultrafast = a.ultrafast ?? b.ultrafast
        guard a.standard == b.standard,
              (b.fast == nil || fast == b.fast),
              (b.ultrafast == nil || ultrafast == b.ultrafast) else { return nil }
        return SpeedRates(standard: a.standard, fast: fast, ultrafast: ultrafast)
    }

    private static func mergeAliasRate(_ a: ModelRate, _ b: ModelRate) -> ModelRate? {
        guard let speed = mergeSpeedRates(
            SpeedRates(standard: a.standard, fast: a.fast, ultrafast: a.ultrafast),
            SpeedRates(standard: b.standard, fast: b.fast, ultrafast: b.ultrafast)
        ) else { return nil }
        let tiers: [ContextTier]
        if a.contextTiers.isEmpty {
            tiers = b.contextTiers
        } else if b.contextTiers.isEmpty {
            tiers = a.contextTiers
        } else {
            guard a.contextTiers.count == b.contextTiers.count else { return nil }
            var merged: [ContextTier] = []
            merged.reserveCapacity(a.contextTiers.count)
            for (ta, tb) in zip(a.contextTiers, b.contextTiers) {
                guard ta.thresholdTokens == tb.thresholdTokens,
                      let r = mergeSpeedRates(ta.rate, tb.rate) else { return nil }
                merged.append(ContextTier(thresholdTokens: ta.thresholdTokens, rate: r))
            }
            tiers = merged
        }
        return ModelRate(standard: speed.standard, fast: speed.fast, ultrafast: speed.ultrafast, contextTiers: tiers)
    }

    private static let firstPartyProviders: Set<String> = [
        "anthropic", "deepseek", "gemini", "meta", "mistral", "openai", "xai",
    ]

    /// `parseRateTable` (LiteLLM document -> normalized-name table, plus bare-name aliases preferring first-party).
    static func parseTable(_ document: [String: Any]) -> [String: ModelRate] {
        var table: [String: ModelRate] = [:]
        table.reserveCapacity(document.count)
        // Sorted so that colliding normalized names resolve the same way on every run.
        for name in document.keys.sorted() {
            guard let e = document[name] as? [String: Any],
                  let standard = readTokenRates(e, "") else { continue }
            let key = normalizeKey(name)
            if key.isEmpty { continue }
            let speed = readSpeedRates(e, standard: standard)
            table[key] = ModelRate(
                standard: speed.standard,
                fast: speed.fast,
                ultrafast: speed.ultrafast,
                contextTiers: readContextTiers(e, standard: standard))
        }
        var candidates: [String: (rate: ModelRate?, firstParty: Bool)] = [:]
        for (key, rate) in table {
            let slash = key.firstIndex(of: "/")
            let alias = slash == nil ? bedrockBaseName(key) : bareName(key)
            if alias.isEmpty || alias == key || table[alias] != nil { continue }
            let firstParty = slash.map { firstPartyProviders.contains(String(key[..<$0])) } ?? false
            if let held = candidates[alias] {
                if firstParty && !held.firstParty {
                    candidates[alias] = (rate, true)
                } else if firstParty == held.firstParty, let h = held.rate {
                    candidates[alias] = (mergeAliasRate(h, rate), firstParty)
                }
            } else {
                candidates[alias] = (rate, firstParty)
            }
        }
        for (alias, entry) in candidates { if let rate = entry.rate { table[alias] = rate } }
        return table
    }

    /// T3 settings: `usagePriceOverrides` (per million tokens) and `usageModelAliases`.
    private static func readSettings() -> (overrides: [String: TokenRates], aliases: [String: String], raw: Data) {
        let path = NSHomeDirectory() + "/.t3/userdata/settings.json"
        guard let data = FileManager.default.contents(atPath: path),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return ([:], [:], Data()) }
        var overrides: [String: TokenRates] = [:]
        for (model, v) in root["usagePriceOverrides"] as? [String: Any] ?? [:] {
            guard let p = v as? [String: Any], let i = finite(p["inputCostPerMillionTokens"]),
                  let o = finite(p["outputCostPerMillionTokens"]) else { continue }
            let cacheWrite = (finite(p["cacheWriteCostPerMillionTokens"]) ?? i) / 1e6
            overrides[model.trimmingCharacters(in: .whitespacesAndNewlines)] = TokenRates(
                input: i / 1e6, output: o / 1e6,
                cacheRead: (finite(p["cacheReadCostPerMillionTokens"]) ?? i) / 1e6,
                cacheCreation: cacheWrite,
                cacheCreation1h: cacheWrite)
        }
        // `resolveModelAliases`: follow chains, drop cycles.
        let raw = (root["usageModelAliases"] as? [String: String]) ?? [:]
        var aliases: [String: String] = [:]
        for model in raw.keys {
            var seen: Set<String> = [model]
            var target = raw[model]!
            while raw[target] != nil, !seen.contains(target) { seen.insert(target); target = raw[target]! }
            if raw[target] == nil { aliases[model] = target }
        }
        let canon = (try? JSONSerialization.data(withJSONObject: ["o": root["usagePriceOverrides"] ?? [:], "a": raw],
                                                 options: [.sortedKeys])) ?? Data()
        return (overrides, aliases, canon)
    }

    /// A single parsed rates file: the table plus a content digest of the parsed prices (ignores wrapper timestamps).
    private struct FileEntry: Sendable {
        let table: [String: ModelRate]
        let digest: Data
        let fetchedAtMs: Double
    }

    /// Holds at most one parsed rate file so Burn does not pin multiple multi-megabyte tables in memory.
    private final class FileCache: @unchecked Sendable {
        private let lock = NSLock()
        private var current: (path: String, stamp: String, entry: FileEntry)?
        // Keep only the validated timestamp when releasing the large parsed table.
        private var t3Fetch: (stamp: String, seconds: Double)?
        func fetchedAt(_ stamp: String) -> Double? {
            lock.lock(); defer { lock.unlock() }
            return t3Fetch?.stamp == stamp ? t3Fetch?.seconds : nil
        }
        func get(_ path: String, _ stamp: String) -> FileEntry? {
            lock.lock(); defer { lock.unlock() }
            guard let c = current, c.path == path, c.stamp == stamp else { return nil }
            return c.entry
        }
        func set(_ path: String, _ stamp: String, _ entry: FileEntry) {
            lock.lock(); defer { lock.unlock() }
            current = (path, stamp, entry)
            if path == ModelRates.t3Path {
                t3Fetch = (stamp, entry.table.isEmpty ? 0 : entry.fetchedAtMs / 1000)
            }
        }
        func clear() {
            lock.lock(); defer { lock.unlock() }
            current = nil
        }
    }
    private static let fileCache = FileCache()

    /// Releases the parsed in-memory rate table once an import finishes so idle memory stays low.
    static func clearCache() { fileCache.clear() }

    private static func hashTable(_ table: [String: ModelRate]) -> Data {
        var hasher = SHA256()
        let zero: UInt8 = 0
        let one: UInt8 = 1
        func feedByte(_ b: UInt8) {
            var v = b
            withUnsafeBytes(of: &v) { hasher.update(bufferPointer: $0) }
        }
        func feedDouble(_ d: Double) {
            var bits = d.bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { hasher.update(bufferPointer: $0) }
        }
        func feedTokenRates(_ r: TokenRates?) {
            guard let r else { feedByte(zero); return }
            feedByte(one)
            feedDouble(r.input); feedDouble(r.output); feedDouble(r.cacheRead)
            feedDouble(r.cacheCreation); feedDouble(r.cacheCreation1h)
        }
        for key in table.keys.sorted() {
            let rate = table[key]!
            var s = key
            s.withUTF8 { hasher.update(bufferPointer: UnsafeRawBufferPointer($0)) }
            feedByte(zero)
            feedTokenRates(rate.standard)
            feedTokenRates(rate.fast)
            feedTokenRates(rate.ultrafast)
            var count = Int64(rate.contextTiers.count).littleEndian
            withUnsafeBytes(of: &count) { hasher.update(bufferPointer: $0) }
            for tier in rate.contextTiers {
                var threshold = tier.thresholdTokens.littleEndian
                withUnsafeBytes(of: &threshold) { hasher.update(bufferPointer: $0) }
                feedTokenRates(tier.rate.standard)
                feedTokenRates(tier.rate.fast)
                feedTokenRates(tier.rate.ultrafast)
            }
        }
        return Data(hasher.finalize())
    }

    /// `wrapped`: T3's file keeps the LiteLLM document under `document`; Burn's own cache is the bare document.
    private static func parseEntry(_ data: Data, wrapped: Bool) -> FileEntry? {
        autoreleasepool {
            guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let doc = wrapped ? root["document"] as? [String: Any] : root else { return nil }
            let table = parseTable(doc)
            return FileEntry(table: table, digest: hashTable(table),
                             fetchedAtMs: (root["fetchedAtMs"] as? NSNumber)?.doubleValue ?? 0)
        }
    }

    private static func fileStamp(_ path: String) -> (stamp: String, mtime: Double)? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        let mtime = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9
        return ("\(st.st_size)|\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec)", mtime)
    }

    /// Validate a new T3 file once. Its modification date can differ from the fetch time after a restore.
    static func sourceStamp(now: Date = .now) -> String? {
        let nowSec = now.timeIntervalSince1970
        let settingsStamp = fileStamp(NSHomeDirectory() + "/.t3/userdata/settings.json")?.stamp ?? "none"
        if let t3 = fileStamp(t3Path) {
            if fileCache.fetchedAt(t3.stamp) == nil { _ = readEntry(t3Path, wrapped: true) }
            guard let fetched = fileCache.fetchedAt(t3.stamp) else { return nil }
            if nowSec - fetched < t3MaxAge {
                return "t3|\(t3.stamp)|\(settingsStamp)|v\(builtinVersion)"
            }
        }
        let cache = UsageStore.supportDir + "/model-rates.json"
        if let c = fileStamp(cache), nowSec - c.mtime < 24 * 3600 {
            return "cache|\(c.stamp)|\(settingsStamp)|v\(builtinVersion)"
        }
        return nil
    }

    private static func readEntry(_ path: String, wrapped: Bool) -> FileEntry? {
        guard let info = fileStamp(path) else { return nil }
        if let hit = fileCache.get(path, info.stamp) { return hit }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: [.mappedIfSafe]),
              let e = parseEntry(data, wrapped: wrapped) else { return nil }
        fileCache.set(path, info.stamp, e)
        return e
    }

    /// The hash covers the raw rates bytes plus T3's overrides / aliases.
    private static func make(_ entry: FileEntry) -> ModelRates {
        let settings = readSettings()
        var hasher = SHA256()
        hasher.update(data: entry.digest)
        hasher.update(data: settings.raw)
        hasher.update(data: Data(builtinVersion.utf8))
        let hash = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return ModelRates(table: entry.table, overrides: settings.overrides, aliases: settings.aliases, hash: hash)
    }

    // MARK: Loading

    private static var t3Path: String { NSHomeDirectory() + "/.t3/userdata/usage-model-rates.json" }

    /// T3's rates copy, then fresh Burn cache, then network, then whatever stale copy exists, then nothing.
    static func load() async -> ModelRates {
        let fm = FileManager.default
        var t3: (rates: ModelRates, age: TimeInterval)?
        if let e = readEntry(t3Path, wrapped: true), !e.table.isEmpty {
            t3 = (make(e), Date().timeIntervalSince1970 - e.fetchedAtMs / 1000)
        }
        if let t3, t3.age < t3MaxAge { return t3.rates }

        let cache = UsageStore.supportDir + "/model-rates.json"
        let age = (try? fm.attributesOfItem(atPath: cache)[.modificationDate] as? Date).flatMap { $0 }
            .map { Date().timeIntervalSince($0) }
        if let age, age < 24 * 3600, let r = readCache(cache) { return r }
        if let (status, data) = try? await httpData(URLRequest(url: sourceURL)), status == 200,
           let e = parseEntry(data, wrapped: false) {
            let r = make(e)
            if r.table.count > 100 {
                try? fm.createDirectory(atPath: UsageStore.supportDir, withIntermediateDirectories: true)
                try? data.write(to: URL(fileURLWithPath: cache), options: .atomic)
                return r
            }
        }
        return readCache(cache) ?? t3?.rates ?? .empty
    }

    /// Rates exactly as T3 has them on disk, regardless of age (verification).
    static func loadT3Only() -> ModelRates? {
        guard let e = readEntry(t3Path, wrapped: true), !e.table.isEmpty else { return nil }
        return make(e)
    }

    private static func readCache(_ path: String) -> ModelRates? {
        guard let e = readEntry(path, wrapped: false), !e.table.isEmpty else { return nil }
        return make(e)
    }
}
