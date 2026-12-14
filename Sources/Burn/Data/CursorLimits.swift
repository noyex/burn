import Foundation

struct CursorLimitsFetcher: LimitsFetcher {
    let provider = ProviderID.cursor

    func isConnected() -> Bool {
        CursorUsage.hasLocalCredentials()
    }

    func fetch() async throws -> ProviderLimits {
        guard let token = await CursorUsage.resolveAccessToken() else { throw LimitsError.notConnected }

        var req = URLRequest(url: URL(string: "\(CursorUsage.baseURL)/aiserver.v1.DashboardService/GetCurrentPeriodUsage")!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        req.setValue("cli", forHTTPHeaderField: "x-cursor-client-type")
        req.httpBody = Data("{}".utf8)
        let (status, data) = try await httpData(req)
        if status == 401 || status == 403 { throw LimitsError.tokenExpired }
        guard status == 200 else { throw LimitsError.http(status) }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LimitsError.badResponse
        }
        return try Self.parse(json, membership: CursorUsage.itemValue("cursorAuth/stripeMembershipType"))
    }

    static func parse(_ json: [String: Any], membership: String?, now: Date = .now) throws -> ProviderLimits {
        if json["code"] as? String == "unauthenticated" { throw LimitsError.tokenExpired }

        let reset = jsonDouble(json["billingCycleEnd"]).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0 / 1000) : nil }
        let usage = json["planUsage"] as? [String: Any]
        var windows: [LimitWindow] = []
        var total = jsonDouble(usage?["totalPercentUsed"])
        if total == nil, let inc = jsonDouble(usage?["includedSpend"]), let lim = jsonDouble(usage?["limit"]), lim > 0 {
            total = inc / lim * 100
        }
        if let total { windows.append(LimitWindow(id: "total", label: "Month", percent: total, resetsAt: reset)) }
        if let auto = jsonDouble(usage?["autoPercentUsed"]) {
            windows.append(LimitWindow(id: "auto", label: "Auto", percent: auto, resetsAt: reset))
        }
        if let api = jsonDouble(usage?["apiPercentUsed"]) {
            windows.append(LimitWindow(id: "api", label: "API", percent: api, resetsAt: reset))
        }
        guard !windows.isEmpty else { throw LimitsError.badResponse }
        return ProviderLimits(provider: .cursor, plan: Self.plan(membership),
                              windows: windows, fetchedAt: now)
    }

    static func plan(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        switch raw.lowercased() {
        case "free": return "Free"
        case "pro": return "Pro"
        case "pro_plus": return "Pro+"
        case "ultra": return "Ultra"
        case "free_trial": return "Trial"
        case "business", "team": return "Team"
        default: return raw.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
}
