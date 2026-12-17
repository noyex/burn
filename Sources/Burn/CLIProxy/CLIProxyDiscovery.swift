import Foundation

/// Finds a CLIProxyAPI running on this Mac without a key: it only calls the proxy's public
/// `/healthz` and `/` routes. Management routes are never probed, because every request to them
/// without a valid key counts toward the proxy's 30-minute ban.
enum CLIProxyDiscovery {
    /// Config files of the Homebrew service (Apple silicon and Intel).
    static let configPaths = ["/opt/homebrew/etc/cliproxyapi.conf", "/usr/local/etc/cliproxyapi.conf"]

    /// Addresses to try, most likely first: the configured port, then the default one.
    static func candidates(hint: CLIProxyConfigHint?) -> [CLIProxyEndpoint] {
        var out: [CLIProxyEndpoint] = []
        for port in [hint?.port, CLIProxyEndpoint.defaultPort].compactMap({ $0 }) {
            for host in CLIProxyEndpoint.Host.allCases {
                if let e = CLIProxyEndpoint(host: host, port: port), !out.contains(e) { out.append(e) }
            }
        }
        return out
    }

    /// Returns the first candidate that answers as CLIProxyAPI, or nil.
    static func discover(
        hint: CLIProxyConfigHint? = CLIProxyConfigHint.read(),
        transport: CLIProxyTransport = URLSessionCLIProxyTransport(timeout: 2)
    ) async -> CLIProxyProbe? {
        if hint?.tlsEnabled == true { return nil }
        for endpoint in candidates(hint: hint) {
            if let probe = try? await probe(endpoint, transport: transport) { return probe }
        }
        return nil
    }

    /// Confirms CLIProxyAPI listens on `endpoint`: `/healthz` answers `{"status":"ok"}` and `/`
    /// carries the server's banner. Sends no key.
    static func probe(_ endpoint: CLIProxyEndpoint, transport: CLIProxyTransport) async throws -> CLIProxyProbe {
        let health = try await transport.send(CLIProxyHTTPRequest(method: "GET", url: endpoint.url("/healthz")))
        guard health.status == 200,
              let h = (try? JSONSerialization.jsonObject(with: health.body)) as? [String: Any],
              h["status"] as? String == "ok"
        else { throw CLIProxyError.notCLIProxy }
        let root = try await transport.send(CLIProxyHTTPRequest(method: "GET", url: endpoint.url("/")))
        guard root.status == 200,
              let r = (try? JSONSerialization.jsonObject(with: root.body)) as? [String: Any],
              r["message"] as? String == "CLI Proxy API Server"
        else { throw CLIProxyError.notCLIProxy }
        return CLIProxyProbe(endpoint: endpoint)
    }
}

/// The two settings discovery needs from the proxy config: port and whether TLS is on. The file
/// also holds API keys, so it is scanned line by line for these keys only and nothing else is
/// kept or returned.
struct CLIProxyConfigHint: Equatable, Sendable {
    var port: Int?
    var tlsEnabled = false

    static func read(paths: [String] = CLIProxyDiscovery.configPaths) -> CLIProxyConfigHint? {
        for path in paths {
            guard let handle = FileHandle(forReadingAtPath: path) else { continue }
            defer { try? handle.close() }
            guard let data = try? handle.read(upToCount: 1024 * 1024),
                  let text = String(data: data, encoding: .utf8) else { continue }
            return parse(text)
        }
        return nil
    }

    /// Reads `server.port` / `server.tls.enable` (v8 layout) or top-level `port` / `tls.enable`
    /// (legacy layout). The v8 value wins when both are present, as in the proxy.
    static func parse(_ text: String) -> CLIProxyConfigHint {
        var legacy = CLIProxyConfigHint()
        var v8 = CLIProxyConfigHint()
        var sawV8Port = false, sawV8TLS = false
        var path: [(indent: Int, key: String)] = []

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.replacingOccurrences(of: "\t", with: "  ")
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") || trimmed.hasPrefix("-") { continue }
            if trimmed == "---" || trimmed == "..." { break }
            guard let colon = trimmed.firstIndex(of: ":") else { continue }
            let indent = line.prefix(while: { $0 == " " }).count
            let key = String(trimmed[..<colon]).trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
            let value = scalar(String(trimmed[trimmed.index(after: colon)...]))
            while let last = path.last, last.indent >= indent { path.removeLast() }
            let keys = path.map(\.key) + [key]
            switch keys {
            case ["port"]: legacy.port = Int(value)
            case ["tls", "enable"]: legacy.tlsEnabled = value.lowercased() == "true"
            case ["server", "port"]: v8.port = Int(value); sawV8Port = true
            case ["server", "tls", "enable"]: v8.tlsEnabled = value.lowercased() == "true"; sawV8TLS = true
            default: break
            }
            if value.isEmpty { path.append((indent, key)) }
        }
        var out = legacy
        if sawV8Port { out.port = v8.port }
        if sawV8TLS { out.tlsEnabled = v8.tlsEnabled }
        if let p = out.port, !(1...65535).contains(p) { out.port = nil }
        return out
    }

    private static func scalar(_ raw: String) -> String {
        var v = raw
        if let hash = v.range(of: " #") { v = String(v[..<hash.lowerBound]) }
        return v.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
    }
}
