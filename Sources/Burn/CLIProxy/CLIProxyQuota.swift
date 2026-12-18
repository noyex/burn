import Foundation

/// Per-account limits for proxy credentials.
///
/// Live reads go through the proxy's `requests/api-call`: Burn names the account by `auth_index`
/// and writes `$TOKEN$` where the token belongs, the proxy fills it in and calls the provider.
/// The account's token never reaches Burn. Only the fixed provider URLs below are ever requested.
enum CLIProxyQuotaReader {
    struct UpstreamCall: Equatable, Sendable {
        let method: String
        let url: String
        let headers: [String: String]
        let body: String?
    }

    static let claudeUsageURL = "https://api.anthropic.com/api/oauth/usage"
    static let codexUsageURL = "https://chatgpt.com/backend-api/wham/usage"
    static let antigravitySummaryURL = "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary"
    static let antigravityModelsURL = "https://cloudcode-pa.googleapis.com/v1internal:fetchAvailableModels"

    private static var antigravityUserAgent: String {
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x64"
        #endif
        return "antigravity/hub/2.24.0 (aidev_client; os_type=darwin; arch=\(arch); cl=963137146)"
    }

    /// Upstream calls for one account, tried in order until one yields windows.
    static func calls(for account: CLIProxyAccount) -> [UpstreamCall] {
        switch account.provider {
        case .claude:
            return [UpstreamCall(method: "GET", url: claudeUsageURL,
                                 headers: ["Authorization": "Bearer $TOKEN$", "anthropic-beta": "oauth-2025-04-20"],
                                 body: nil)]
        case .codex:
            var headers = ["Authorization": "Bearer $TOKEN$", "User-Agent": "codex_cli_rs"]
            if let id = account.chatGPTAccountID { headers["ChatGPT-Account-Id"] = id }
            return [UpstreamCall(method: "GET", url: codexUsageURL, headers: headers, body: nil)]
        case .antigravity:
            let body: String = if let project = account.projectID,
                                  let data = try? JSONSerialization.data(withJSONObject: ["project": project]),
                                  let text = String(data: data, encoding: .utf8) { text } else { "{}" }
            let headers = ["Authorization": "Bearer $TOKEN$", "Content-Type": "application/json",
                           "User-Agent": antigravityUserAgent]
            return [UpstreamCall(method: "POST", url: antigravitySummaryURL, headers: headers, body: body),
                    UpstreamCall(method: "POST", url: antigravityModelsURL, headers: headers, body: body)]
        case .other:
            return []
        }
    }

    /// Parses a provider response body (already unwrapped from `api-call`).
    static func parse(_ json: [String: Any], for account: CLIProxyAccount, call: UpstreamCall,
                      requestedAt: Date) -> CLIProxyQuota? {
        let windows: [LimitWindow]
        var plan: String?
        switch account.provider {
        case .claude:
            windows = claudeWindows(json)
            plan = claudePlan(organizationType: account.claudeOrganizationType, tier: account.claudeRateLimitTier)
        case .codex:
            windows = codexWindows(json)
            plan = codexPlan(json["plan_type"] as? String ?? account.codexPlan)
        case .antigravity:
            windows = call.url == antigravitySummaryURL
                ? AntigravityLimitsFetcher.parseSummary(json, requestedAt: requestedAt)
                : AntigravityLimitsFetcher.parseModels(json)
            plan = nil
        case .other:
            return nil
        }
        guard !windows.isEmpty else { return nil }
        return CLIProxyQuota(plan: plan, windows: windows, source: .live, fetchedAt: requestedAt)
    }

    // MARK: - Live responses (same shapes Burn reads directly, see ClaudeLimits / CodexLimits)

    static func claudeWindows(_ json: [String: Any]) -> [LimitWindow] {
        let keys: [(String, String, String)] = [
            ("five_hour", "5h", "5h"), ("seven_day", "week", "Week"),
            ("seven_day_opus", "week_opus", "Opus"), ("seven_day_sonnet", "week_sonnet", "Sonnet"),
        ]
        var windows = keys.compactMap { key, id, label -> LimitWindow? in
            guard let w = json[key] as? [String: Any], let pct = jsonDouble(w["utilization"]) else { return nil }
            return LimitWindow(id: id, label: label, percent: pct,
                               resetsAt: (w["resets_at"] as? String).flatMap(CLIProxyDate.parse))
        }
        for l in json["limits"] as? [[String: Any]] ?? [] {
            guard l["kind"] as? String == "weekly_scoped", let pct = jsonDouble(l["percent"]),
                  let model = (l["scope"] as? [String: Any])?["model"] as? [String: Any],
                  let name = model["display_name"] as? String, !name.isEmpty else { continue }
            let id = "week_" + name.lowercased().replacingOccurrences(of: " ", with: "_")
            if windows.contains(where: { $0.id == id }) { continue }
            windows.append(LimitWindow(id: id, label: name, percent: pct,
                                       resetsAt: (l["resets_at"] as? String).flatMap(CLIProxyDate.parse), minor: true))
        }
        return windows
    }

    static func codexWindows(_ json: [String: Any]) -> [LimitWindow] {
        let rate = json["rate_limit"] as? [String: Any]
        let windows = ["primary_window", "secondary_window"].compactMap { key -> LimitWindow? in
            guard let w = rate?[key] as? [String: Any], let pct = jsonDouble(w["used_percent"]) else { return nil }
            let (id, label) = codexWindowName(seconds: jsonDouble(w["limit_window_seconds"]) ?? 0)
            return LimitWindow(id: id, label: label, percent: pct,
                               resetsAt: jsonDouble(w["reset_at"]).map { Date(timeIntervalSince1970: $0) })
        }
        return windows.sorted { ($0.resetsAt ?? .distantFuture) < ($1.resetsAt ?? .distantFuture) }
    }

    static func codexWindowName(seconds: Double) -> (String, String) {
        switch seconds {
        case 18000: return ("5h", "5h")
        case 604_800: return ("week", "Week")
        case (28 * 86400)...(31 * 86400): return ("month", "Month")
        default:
            let hours = Int((seconds / 3600).rounded())
            if hours >= 48 && hours % 24 == 0 { return ("\(hours / 24)d", "\(hours / 24)d") }
            return ("\(hours)h", "\(hours)h")
        }
    }

    static func codexPlan(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        switch raw.lowercased() {
        case "free": return "Free"
        case "plus": return "Plus"
        case "pro": return "Pro"
        case "prolite", "pro_lite": return "Pro Lite"
        case "team": return "Team"
        default: return raw.capitalized
        }
    }

    /// `organization_type` is e.g. `claude_max`, `rate_limit_tier` e.g. `default_claude_max_20x`.
    static func claudePlan(organizationType: String?, tier: String?) -> String? {
        let tier = tier?.lowercased() ?? ""
        let org = organizationType?.lowercased() ?? ""
        if tier.contains("20x") { return "Max 20x" }
        if tier.contains("5x") { return "Max 5x" }
        for (needle, plan) in [("max", "Max"), ("pro", "Pro"), ("team", "Team"), ("enterprise", "Enterprise")]
        where org.contains(needle) || tier.contains(needle) {
            return plan
        }
        return nil
    }

    // MARK: - Passive signals

    /// Limits from the rate-limit headers the proxy recorded on its last request with this
    /// account (`quota.signals` in the credential list). No request is made. Claude and Codex
    /// only; the proxy does not record them for other providers.
    static func observed(_ account: CLIProxyAccount) -> CLIProxyQuota? {
        let s = account.quotaSignals
        guard !s.isEmpty, let observedAt = account.quotaObservedAt else { return nil }
        var windows: [LimitWindow] = []
        var plan: String?
        switch account.provider {
        case .claude:
            for (key, id, label) in [("5h", "5h", "5h"), ("7d", "week", "Week")] {
                guard let used = jsonDouble(s["anthropic-ratelimit-unified-\(key)-utilization"]) else { continue }
                let reset = jsonDouble(s["anthropic-ratelimit-unified-\(key)-reset"]).map { Date(timeIntervalSince1970: $0) }
                windows.append(LimitWindow(id: id, label: label, percent: used * 100, resetsAt: reset))
            }
            plan = claudePlan(organizationType: account.claudeOrganizationType, tier: account.claudeRateLimitTier)
        case .codex:
            for slot in ["primary", "secondary"] {
                guard let used = jsonDouble(s["x-codex-\(slot)-used-percent"]) else { continue }
                let minutes = jsonDouble(s["x-codex-\(slot)-window-minutes"]) ?? 0
                let (id, label) = codexWindowName(seconds: minutes * 60)
                let reset: Date? = if let at = jsonDouble(s["x-codex-\(slot)-reset-at"]) {
                    Date(timeIntervalSince1970: at)
                } else if let after = jsonDouble(s["x-codex-\(slot)-reset-after-seconds"]) {
                    observedAt.addingTimeInterval(after)
                } else {
                    nil
                }
                windows.append(LimitWindow(id: id, label: label, percent: used, resetsAt: reset))
            }
            windows.sort { ($0.resetsAt ?? .distantFuture) < ($1.resetsAt ?? .distantFuture) }
            plan = codexPlan(s["x-codex-plan-type"] ?? account.codexPlan)
        case .antigravity, .other:
            return nil
        }
        guard !windows.isEmpty else { return nil }
        return CLIProxyQuota(plan: plan, windows: windows, source: .observed, fetchedAt: observedAt)
    }
}

/// Go's RFC 3339 timestamps carry up to nine fractional digits, which `ISO8601DateFormatter`
/// does not accept. The fraction is cut to milliseconds first.
enum CLIProxyDate {
    static func parse(_ raw: String) -> Date? {
        var text = raw.trimmingCharacters(in: .whitespaces)
        if let dot = text.firstIndex(of: "."), let end = text[dot...].firstIndex(where: { !$0.isNumber && $0 != "." }) {
            let digits = text[text.index(after: dot)..<end]
            text.replaceSubrange(dot..<end, with: "." + digits.prefix(3).padding(toLength: 3, withPad: "0", startingAt: 0))
        }
        return parseISODate(text)
    }
}
