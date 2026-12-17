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
    private var handler: ((CLIProxyHTTPRequest) -> Reply?)?
    private var _requests: [CLIProxyHTTPRequest] = []
    private var _down = false
    private var _refused = 0
    private var held: Set<String> = []
    private var parked: [String: [CheckedContinuation<Void, Never>]] = [:]

    var requests: [CLIProxyHTTPRequest] { lock.withLock { _requests } }
    /// Requests that found nothing listening (sent while `down`).
    var refused: Int { lock.withLock { _refused } }

    /// While down, every request fails as if nothing listened, and none is recorded.
    var down: Bool {
        get { lock.withLock { _down } }
        set { lock.withLock { _down = newValue } }
    }

    /// Queues replies for a route; the last one repeats.
    func on(_ route: String, _ reply: Reply...) {
        lock.withLock { replies[route, default: []].append(contentsOf: reply) }
    }

    /// Answers before the queued replies when it returns one (per account, per port).
    func handle(_ body: @escaping (CLIProxyHTTPRequest) -> Reply?) {
        lock.withLock { handler = body }
    }

    /// Requests whose route starts with `prefix` (`"GET :8317/v8/..."` or `"GET /v8/..."`) wait
    /// until `release`.
    func hold(_ prefix: String) { _ = lock.withLock { held.insert(prefix) } }

    func release(_ prefix: String) {
        let waiting: [CheckedContinuation<Void, Never>] = lock.withLock {
            held.remove(prefix)
            return parked.removeValue(forKey: prefix) ?? []
        }
        waiting.forEach { $0.resume() }
    }

    func parkedCount(_ prefix: String) -> Int { lock.withLock { parked[prefix]?.count ?? 0 } }

    /// Waits (bounded) until a held request arrived.
    func waitUntilParked(_ prefix: String) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while parkedCount(prefix) == 0, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    func count(_ route: String) -> Int {
        requests.filter { "\($0.method) \($0.url.path)" == route }.count
    }

    func send(_ request: CLIProxyHTTPRequest) async throws -> CLIProxyHTTPResponse {
        let route = "\(request.method) \(request.url.path)"
        let ported = "\(request.method) :\(request.url.port ?? 0)\(request.url.path)"
        let isDown = lock.withLock {
            if _down { _refused += 1 }
            return _down
        }
        if isDown { throw CLIProxyError.notRunning }
        let prefix = lock.withLock { held.first { route.hasPrefix($0) || ported.hasPrefix($0) } }
        if let prefix {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let parkedNow = lock.withLock {
                    guard held.contains(prefix) else { return false }
                    parked[prefix, default: []].append(continuation)
                    return true
                }
                if !parkedNow { continuation.resume() }
            }
        }
        let reply: Reply? = lock.withLock {
            _requests.append(request)
            if let reply = handler?(request) { return reply }
            guard var queue = replies[route], !queue.isEmpty else { return nil }
            let next = queue.count > 1 ? queue.removeFirst() : queue[0]
            replies[route] = queue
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

    static func json(_ request: CLIProxyHTTPRequest) -> [String: Any]? {
        request.body.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
    }
}

/// A clock tests move by hand.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date
    private let start = ContinuousClock.now
    private var offset: Duration = .zero

    init(_ date: Date = Date(timeIntervalSince1970: 1_797_501_600)) { self.date = date }

    var now: Date { lock.withLock { date } }
    var instant: ContinuousClock.Instant { lock.withLock { start + offset } }

    func advance(_ seconds: TimeInterval) {
        lock.withLock {
            date = date.addingTimeInterval(seconds)
            offset += .milliseconds(Int(seconds * 1000))
        }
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
    func set(_ key: String, for endpoint: CLIProxyEndpoint) { lock.withLock { keys[endpoint] = key } }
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
