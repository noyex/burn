import Foundation

struct CLIProxyHTTPRequest: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    var method: String
    var url: URL
    var headers: [String: String] = [:]
    var body: Data?

    /// Never prints header values: one of them is the management key.
    var description: String { "\(method) \(url.path) [\(headers.keys.sorted().joined(separator: ", "))]" }
    var debugDescription: String { description }
}

struct CLIProxyHTTPResponse: Sendable {
    let status: Int
    /// Header names lowercased.
    let headers: [String: String]
    let body: Data

    func header(_ name: String) -> String? { headers[name.lowercased()] }
}

/// Sends one request to the local proxy. A fake stands in for it in tests.
protocol CLIProxyTransport: Sendable {
    func send(_ request: CLIProxyHTTPRequest) async throws -> CLIProxyHTTPResponse
}

/// URLSession transport locked down for a secret-bearing loopback API: no system or PAC proxy
/// (it could forward the key off the machine), no redirects (a 3xx would replay the key to its
/// target), no cookies, no cache, no stored credentials.
final class URLSessionCLIProxyTransport: CLIProxyTransport {
    static let maxBodyBytes = 16 * 1024 * 1024

    private let session: URLSession

    init(timeout: TimeInterval = 10, protocolClasses: [AnyClass]? = nil) {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [
            "HTTPEnable": false, "HTTPSEnable": false, "SOCKSEnable": false,
            "ProxyAutoConfigEnable": false, "ProxyAutoDiscoveryEnable": false,
        ]
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout * 3
        config.waitsForConnectivity = false
        if let protocolClasses { config.protocolClasses = protocolClasses }
        session = URLSession(configuration: config, delegate: RedirectRefuser(), delegateQueue: nil)
    }

    deinit { session.finishTasksAndInvalidate() }

    func send(_ request: CLIProxyHTTPRequest) async throws -> CLIProxyHTTPResponse {
        guard CLIProxyEndpoint.isLoopback(request.url) else { throw CLIProxyError.nonLoopback }
        var req = URLRequest(url: request.url)
        req.httpMethod = request.method
        req.httpBody = request.body
        req.httpShouldHandleCookies = false
        for (name, value) in request.headers { req.setValue(value, forHTTPHeaderField: name) }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch let error as URLError {
            switch error.code {
            case .cannotConnectToHost, .networkConnectionLost, .cannotFindHost, .notConnectedToInternet:
                throw CLIProxyError.notRunning
            case .timedOut: throw CLIProxyError.timedOut
            default: throw CLIProxyError.transport(error.code.rawValue)
            }
        }
        guard let http = response as? HTTPURLResponse else { throw CLIProxyError.badResponse }
        if (300..<400).contains(http.statusCode) { throw CLIProxyError.redirectRefused }
        guard data.count <= Self.maxBodyBytes else { throw CLIProxyError.badResponse }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            if let k = key as? String, let v = value as? String { headers[k.lowercased()] = v }
        }
        return CLIProxyHTTPResponse(status: http.statusCode, headers: headers, body: data)
    }
}

private final class RedirectRefuser: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}
