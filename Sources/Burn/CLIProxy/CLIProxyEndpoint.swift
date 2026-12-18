import Foundation

/// Where a local CLIProxyAPI server listens. Only loopback addresses can be expressed, so the
/// management key never leaves the machine, whatever a config file or the user types.
struct CLIProxyEndpoint: Hashable, Sendable, CustomStringConvertible {
    enum Host: String, Sendable, CaseIterable {
        case ipv4 = "127.0.0.1"
        case ipv6 = "::1"
    }

    static let defaultPort = 8317
    static let standard = CLIProxyEndpoint(host: .ipv4, port: defaultPort)!

    let host: Host
    let port: Int

    init?(host: Host = .ipv4, port: Int) {
        guard (1...65535).contains(port) else { return nil }
        self.host = host
        self.port = port
    }

    /// Parses what a user may type: `8317`, `localhost:8317`, `127.0.0.1:8317`, `[::1]:8317`,
    /// `http://localhost:8317/`. Anything that is not plain HTTP on loopback is rejected
    /// (other hosts, `https`, credentials, paths, queries). `localhost` is mapped to 127.0.0.1
    /// rather than resolved, so a hosts-file entry cannot point it elsewhere.
    init?(string raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 256 else { return nil }
        if let port = Int(text) {
            self.init(host: .ipv4, port: port)
            return
        }
        let withScheme = text.contains("://") ? text : "http://" + text
        guard let parts = URLComponents(string: withScheme),
              parts.scheme?.lowercased() == "http",
              parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/",
              let rawHost = parts.host?.lowercased()
        else { return nil }
        let host: Host
        switch rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]")) {
        case "127.0.0.1", "localhost": host = .ipv4
        case "::1": host = .ipv6
        default: return nil
        }
        self.init(host: host, port: parts.port ?? Self.defaultPort)
    }

    var baseURL: URL {
        let hostPart = host == .ipv6 ? "[::1]" : host.rawValue
        return URL(string: "http://\(hostPart):\(port)")!
    }

    /// Builds a URL on this endpoint. `path` is a fixed API path written in code, never user
    /// input; query values are percent-encoded here (including `+`, `&` and `=`).
    func url(_ path: String, query: [(String, String)] = []) -> URL {
        precondition(path.hasPrefix("/") && !path.contains("..") && !path.contains("//"), "invalid API path")
        var url = baseURL.absoluteString + path
        if !query.isEmpty {
            url += "?" + query.map { "\(Self.encode($0.0))=\(Self.encode($0.1))" }.joined(separator: "&")
        }
        return URL(string: url)!
    }

    /// Keychain account / Credential Manager target suffix for this endpoint's management key.
    var secretAccount: String { "\(host.rawValue)|\(port)" }

    var description: String { host == .ipv6 ? "[::1]:\(port)" : "\(host.rawValue):\(port)" }

    private static let queryAllowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~")
        return set
    }()

    static func encode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: queryAllowed) ?? ""
    }

    /// True when `url` points at a loopback CLIProxyAPI address over plain HTTP. The transport
    /// checks every request against this before sending anything.
    static func isLoopback(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "http", url.user == nil, url.password == nil,
              let host = url.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        else { return false }
        return host == Host.ipv4.rawValue || host == Host.ipv6.rawValue
    }
}
