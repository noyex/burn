import Foundation
@testable import Burn

/// Scripted CLIProxyAPI: answers by "METHOD /path" and records every request. Nothing goes on
/// the network.
final class FakeCLIProxyTransport: CLIProxyTransport, @unchecked Sendable {
    struct Reply {
        var status = 200
        var headers: [String: String] = [:]
        var body: Any = [String: Any]()
    }

    private let lock = NSLock()
    private var replies: [String: [Reply]] = [:]
    private var _requests: [CLIProxyHTTPRequest] = []

    var requests: [CLIProxyHTTPRequest] { lock.withLock { _requests } }

    /// Queues replies for a route; the last one repeats.
    func on(_ route: String, _ reply: Reply...) {
        lock.withLock { replies[route, default: []].append(contentsOf: reply) }
    }

    func send(_ request: CLIProxyHTTPRequest) async throws -> CLIProxyHTTPResponse {
        let reply: Reply? = lock.withLock {
            _requests.append(request)
            let key = "\(request.method) \(request.url.path)"
            guard var queue = replies[key], !queue.isEmpty else { return nil }
            let next = queue.count > 1 ? queue.removeFirst() : queue[0]
            replies[key] = queue
            return next
        }
        guard let reply else { throw CLIProxyError.notRunning }
        let data: Data = if let d = reply.body as? Data { d } else {
            try JSONSerialization.data(withJSONObject: reply.body, options: [.fragmentsAllowed])
        }
        var headers: [String: String] = [:]
        for (k, v) in reply.headers { headers[k.lowercased()] = v }
        return CLIProxyHTTPResponse(status: reply.status, headers: headers, body: data)
    }

    func lastJSON() -> [String: Any]? {
        guard let body = requests.last?.body else { return nil }
        return (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
    }
}

final class FakeCLIProxySecrets: CLIProxySecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [CLIProxyEndpoint: String] = [:]

    init(_ key: String? = nil, endpoint: CLIProxyEndpoint = .standard) {
        if let key { keys[endpoint] = key }
    }

    func managementKey(for endpoint: CLIProxyEndpoint) throws -> String? { lock.withLock { keys[endpoint] } }
    func setManagementKey(_ key: String, for endpoint: CLIProxyEndpoint) throws {
        let valid = try CLIProxyManagementKey.validated(key)
        lock.withLock { keys[endpoint] = valid }
    }
    func removeManagementKey(for endpoint: CLIProxyEndpoint) throws { _ = lock.withLock { keys.removeValue(forKey: endpoint) } }
}

enum CLIProxyFixtures {
    /// Shape of `GET /v8/management/credentials` from CLIProxyAPI 8.1.28 (`buildAuthFileEntryLocked`),
    /// with made-up identities.
    static var credentials: [String: Any] { [
        "observed_at": "2026-12-17T10:00:00.123456789Z",
        "files": [
            [
                "id": "codex-dev@example.com-pro.json", "auth_index": "a1b2c3", "name": "codex-dev@example.com-pro.json",
                "type": "codex", "provider": "codex", "label": "dev@example.com", "status": "active",
                "status_message": "", "disabled": false, "unavailable": false, "runtime_only": false,
                "source": "file", "path": "/Users/someone/.cli-proxy-api/codex-dev@example.com-pro.json",
                "email": "dev@example.com", "account_type": "oauth",
                "id_token": ["chatgpt_account_id": "acct-123", "plan_type": "pro"],
                "last_refresh": "2026-12-17T09:58:01.5Z",
                "quota": [
                    "observed_at": "2026-12-17T09:59:00.987654321Z",
                    "signals": [
                        "X-Codex-Plan-Type": "pro",
                        "X-Codex-Primary-Used-Percent": "48",
                        "X-Codex-Primary-Window-Minutes": "300",
                        "X-Codex-Primary-Reset-After-Seconds": "600",
                        "X-Codex-Secondary-Used-Percent": "12",
                        "X-Codex-Secondary-Window-Minutes": "10080",
                        "X-Codex-Secondary-Reset-At": "1798000000",
                    ],
                ],
                "requires_sign_in": false, "quota_blocked": false, "priority": 2, "weight": 3,
                "siwc_status": "off",
            ],
            [
                "id": "claude-max.json", "auth_index": "d4e5f6", "name": "claude-max.json", "provider": "claude",
                "status": "error", "status_message": "quota exhausted", "disabled": false, "unavailable": true,
                "email": "max@example.com", "organization_type": "claude_max",
                "rate_limit_tier": "default_claude_max_20x", "next_retry_after": "2026-12-17T12:00:00Z",
                "quota": [
                    "observed_at": "2026-12-17T09:00:00Z",
                    "signals": [
                        "Anthropic-Ratelimit-Unified-5h-Utilization": "0.23",
                        "Anthropic-Ratelimit-Unified-5h-Reset": "1797990000",
                        "Anthropic-Ratelimit-Unified-7d-Utilization": "0.73",
                    ],
                ],
                "quota_blocked": true,
            ],
            [
                "id": "antigravity-x.json", "auth_index": "0789ab", "name": "antigravity-x.json",
                "provider": "antigravity", "status": "active", "disabled": true, "project_id": "proj-42",
                "quota": ["signals": [String: String]()],
            ],
            ["id": "kimi.json", "auth_index": "ffff", "name": "kimi.json", "provider": "kimi", "status": "active"],
        ],
    ] }
}
