import Foundation

/// A made-up CLIProxyAPI for `--preview --proxy-demo[=state]`: screenshots and UI checks without
/// a real proxy, real accounts, the Keychain or Homebrew. States: `connected` (default),
/// `needsKey`, `notFound`, `off` (management key not set in the proxy).
enum CLIProxyDemo {
    static var requested: String? {
        guard let flag = CommandLine.arguments.first(where: { $0.hasPrefix("--proxy-demo") }) else { return nil }
        let parts = flag.split(separator: "=", maxSplits: 1)
        return parts.count == 2 ? String(parts[1]) : "connected"
    }

    @MainActor
    static func environment(_ state: String, defaults: UserDefaults? = nil) -> CLIProxyEnvironment {
        let transport = DemoTransport(state: state)
        let secrets = DemoSecrets(key: state == "connected" || state == "off" || state == "locked" ? "demo" : nil)
        let suite = "burn.proxy-demo.\(state)"
        let resolvedDefaults: UserDefaults
        if let defaults {
            precondition(defaults !== UserDefaults.standard, "Demo CLIProxyEnvironment must never use UserDefaults.standard")
            resolvedDefaults = defaults
        } else {
            guard let created = UserDefaults(suiteName: suite), created !== UserDefaults.standard else {
                preconditionFailure("Could not create isolated UserDefaults suite '\(suite)'")
            }
            resolvedDefaults = created
        }
        resolvedDefaults.removeObject(forKey: CLIProxyController.endpointKey)
        return CLIProxyEnvironment(
            configHint: { nil },
            probe: { (try? await CLIProxyDiscovery.probe($0, transport: transport)) != nil },
            makeClient: { CLIProxyClient(endpoint: $0, transport: transport, secrets: secrets) },
            service: DemoService(state: state),
            openURL: { _ in },
            openFile: { _ in },
            createConfig: { _, _ in },
            defaults: resolvedDefaults,
            pollInterval: .seconds(2))
    }

    private struct DemoService: CLIProxyServiceControl {
        let state: String
        func detect() async -> CLIProxyInstall {
            if state == "setup" {
                return CLIProxyInstall(kind: .homebrewAvailable, brewPath: "/opt/homebrew/bin/brew",
                                       configPath: "/opt/homebrew/etc/cliproxyapi.conf", configExists: false)
            }
            if state == "manual" { return .manual }
            return CLIProxyInstall(kind: .homebrew, brewPath: "/opt/homebrew/bin/brew",
                                   configPath: "/opt/homebrew/etc/cliproxyapi.conf", configExists: state != "noConfig")
        }
        func run(_ command: CLIProxyServiceCommand, on install: CLIProxyInstall) async throws {}
    }

    private final class DemoSecrets: CLIProxySecretStore, @unchecked Sendable {
        private let lock = NSLock()
        private var key: String?
        init(key: String?) { self.key = key }
        func managementKey(for endpoint: CLIProxyEndpoint) throws -> String? { lock.withLock { key } }
        func setManagementKey(_ key: String, for endpoint: CLIProxyEndpoint) throws { lock.withLock { self.key = key } }
        func removeManagementKey(for endpoint: CLIProxyEndpoint) throws { lock.withLock { key = nil } }
    }

    private struct DemoTransport: CLIProxyTransport {
        let state: String

        func send(_ request: CLIProxyHTTPRequest) async throws -> CLIProxyHTTPResponse {
            if state == "notFound" || state == "setup" || state == "manual" || state == "noConfig" {
                throw CLIProxyError.notRunning
            }
            func ok(_ body: Any, _ headers: [String: String] = [:]) throws -> CLIProxyHTTPResponse {
                CLIProxyHTTPResponse(status: 200, headers: headers,
                                     body: try JSONSerialization.data(withJSONObject: body, options: [.fragmentsAllowed]))
            }
            switch (request.method, request.url.path) {
            case ("GET", "/healthz"): return try ok(["status": "ok"])
            case ("GET", "/"): return try ok(["message": "CLI Proxy API Server"])
            default: break
            }
            if state == "off" {
                return CLIProxyHTTPResponse(status: 403, headers: [:], body: Data(#"{"error":"remote management key not set"}"#.utf8))
            }
            if state == "locked" {
                return CLIProxyHTTPResponse(status: 403, headers: [:], body: Data(#"{"error":"IP banned for 30 minutes"}"#.utf8))
            }
            switch (request.method, request.url.path) {
            case ("GET", "/v8/management/server/server-id"):
                return try ok(["server-id": "demo"], ["x-cpa-version": "8.1.28"])
            case ("GET", "/v8/management/credentials"):
                return try ok(["files": Self.accounts()])
            case ("GET", "/v8/management/credentials/models"):
                return try ok(["models": [
                    ["id": "gpt-5.5", "display_name": "GPT-5.5"], ["id": "gpt-5.5-codex", "display_name": "GPT-5.5 Codex"],
                    ["id": "gpt-5.5-mini", "display_name": "GPT-5.5 mini"],
                ]])
            case ("GET", "/v8/management/config/routing"):
                return try ok(["strategy": "fill-first", "session-affinity": true, "session-affinity-ttl": "1h"], ["etag": "\"demo\""])
            case ("POST", "/v8/management/requests/api-call"):
                return try ok(Self.quota(request.body))
            default:
                return try ok([String: Any]())
            }
        }

        static func quota(_ body: Data?) -> [String: Any] {
            let json = body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
            let reset = { (hours: Double) in ISO8601DateFormatter().string(from: .now.addingTimeInterval(hours * 3600)) }
            let inner: [String: Any] = switch json?["auth_index"] as? String {
            case "demo-claude":
                ["five_hour": ["utilization": 34, "resets_at": reset(2)], "seven_day": ["utilization": 61, "resets_at": reset(70)]]
            case "demo-codex-2":
                ["rate_limit": [
                    "primary_window": ["used_percent": 88, "limit_window_seconds": 18000, "reset_at": Date.now.timeIntervalSince1970 + 2400],
                    "secondary_window": ["used_percent": 47, "limit_window_seconds": 604_800, "reset_at": Date.now.timeIntervalSince1970 + 300_000],
                ]]
            default:
                ["rate_limit": [
                    "primary_window": ["used_percent": 12, "limit_window_seconds": 18000, "reset_at": Date.now.timeIntervalSince1970 + 9000],
                    "secondary_window": ["used_percent": 29, "limit_window_seconds": 604_800, "reset_at": Date.now.timeIntervalSince1970 + 400_000],
                ]]
            }
            let text = (try? JSONSerialization.data(withJSONObject: inner)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
            return ["status_code": 200, "body": text]
        }

        static func accounts() -> [[String: Any]] { [
            ["name": "claude-studio.json", "auth_index": "demo-claude", "provider": "claude", "email": "studio@example.com",
             "status": "active", "rate_limit_tier": "default_claude_max_5x", "organization_type": "claude_max", "priority": 1],
            ["name": "codex-work.json", "auth_index": "demo-codex-1", "provider": "codex", "email": "work@example.com",
             "status": "active", "id_token": ["plan_type": "pro"], "priority": 1, "weight": 2],
            ["name": "codex-side.json", "auth_index": "demo-codex-2", "provider": "codex", "email": "side@example.com",
             "status": "error", "status_message": "cooling down", "unavailable": true, "quota_blocked": true,
             "next_retry_after": ISO8601DateFormatter().string(from: .now.addingTimeInterval(2400)),
             "id_token": ["plan_type": "plus"]],
            ["name": "antigravity-lab.json", "auth_index": "demo-ag", "provider": "antigravity", "email": "lab@example.com",
             "status": "disabled", "disabled": true],
            ["name": "gemini-old.json", "auth_index": "demo-gemini", "provider": "gemini", "status": "active"],
        ] }
    }
}

extension CLIProxyEnvironment {
    /// Never finds a proxy and never reaches Keychain, Homebrew, the network or the user's
    /// defaults. What sandboxes and tests get unless they pass a demo proxy.
    @MainActor static func offline(defaults: UserDefaults? = nil) -> CLIProxyEnvironment {
        let isolatedDefaults: UserDefaults
        if let defaults {
            precondition(defaults !== UserDefaults.standard, "Offline CLIProxyEnvironment must never use UserDefaults.standard")
            isolatedDefaults = defaults
        } else {
            let suite = "Burn.ProxyOffline.\(UUID().uuidString)"
            guard let created = UserDefaults(suiteName: suite), created !== UserDefaults.standard else {
                preconditionFailure("Could not create isolated UserDefaults suite '\(suite)'")
            }
            isolatedDefaults = created
        }
        isolatedDefaults.removeObject(forKey: CLIProxyController.endpointKey)
        return CLIProxyDemo.environment("manual", defaults: isolatedDefaults)
    }

    @MainActor static var offline: CLIProxyEnvironment { offline(defaults: nil) }
}
