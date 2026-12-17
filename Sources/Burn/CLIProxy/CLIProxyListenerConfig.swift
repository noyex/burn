import Foundation

/// A launch guard, separate from the best-effort hints used to discover running proxies.
/// Only accept an explicit numeric loopback bind from an unambiguous block mapping.
enum CLIProxyListenerConfig {
    private static let maxBytes = 1024 * 1024

    static func read(_ path: String) -> CLIProxyEndpoint? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let file = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: maxBytes + 1), data.count <= maxBytes,
              let text = String(data: data, encoding: .utf8) else { return nil }
        return parse(text)
    }

    static func parse(_ text: String) -> CLIProxyEndpoint? {
        let text = text.replacingOccurrences(of: "\r\n", with: "\n")
        guard !text.unicodeScalars.contains(where: {
            $0.value != 10 && (CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0))
        }) else { return nil }
        var lines: [Line] = []
        for raw in text.split(separator: "\n") {
            let indent = raw.prefix(while: { $0 == " " }).count
            let content = raw.dropFirst(indent)
            if content.isEmpty || content.hasPrefix("#") { continue }
            // A restricted YAML subset. No document overlays, explicit keys, merge keys,
            // aliases, tags or multiline scalars can affect the mapping we inspect.
            guard let match = content.wholeMatch(of: /(?:- +)?(?:([a-zA-Z0-9_.\/-]+):(?: +|$))?(.*)/),
                  !content.hasPrefix("---"), !content.hasPrefix("..."),
                  inlineScalar(String(match.2)) else { return nil }
            let item = content == "-" || content.hasPrefix("- ")
            let key = item ? nil : match.1.map(String.init)
            lines.append(Line(indent: indent, key: key, item: item, value: uncomment(String(match.2))))
        }
        guard lines.first?.indent == 0, let root = mapping(lines[...]),
              root["config-version"].map({ $0.children.isEmpty && $0.value == "8" }) ?? true,
              root["server"].map({ $0.value.isEmpty }) ?? true,
              let server = mapping(root["server"]?.children ?? [])
        else { return nil }
        let modern = server["host"] ?? root["host"]
        guard let host = modern, host.children.isEmpty else { return nil }
        // Go's listener constructs host:port directly, so config IPv6 uses brackets.
        let address: CLIProxyEndpoint.Host
        switch host.value {
        case "127.0.0.1", "\"127.0.0.1\"", "'127.0.0.1'": address = .ipv4
        case "\"[::1]\"", "'[::1]'": address = .ipv6
        default: return nil
        }
        let port = server["port"] ?? root["port"]
        guard let port, port.children.isEmpty, port.value.wholeMatch(of: /[1-9][0-9]{0,4}/) != nil,
              let number = Int(port.value) else { return nil }
        if let tls = server["tls"] ?? root["tls"] {
            guard tls.value.isEmpty, let fields = mapping(tls.children),
                  fields["enable"].map({ $0.children.isEmpty && $0.value == "false" }) ?? true
            else { return nil }
        }
        return CLIProxyEndpoint(host: address, port: number)
    }

    private struct Line {
        let indent: Int
        let key: String?
        /// A sequence entry (`- x`). YAML lets these sit at their parent key's indent.
        let item: Bool
        let value: String
    }

    private struct Entry {
        let value: String
        let children: ArraySlice<Line>
    }

    private static func mapping(_ lines: ArraySlice<Line>) -> [String: Entry]? {
        guard let indent = lines.first?.indent else { return [:] }
        var entries: [String: Entry] = [:]
        var index = lines.startIndex
        while index < lines.endIndex {
            let line = lines[index]
            guard line.indent == indent, let key = line.key, entries[key] == nil else { return nil }
            let start = index + 1
            index = start
            while index < lines.endIndex,
                  lines[index].indent > indent || (lines[index].indent == indent && lines[index].item) {
                index += 1
            }
            entries[key] = Entry(value: line.value, children: lines[start..<index])
        }
        return entries
    }

    private static func uncomment(_ value: String) -> String {
        if value.hasPrefix("#") { return "" }
        return (value.components(separatedBy: " #").first ?? "").trimmingCharacters(in: .whitespaces)
    }

    /// Inline values must end on their own line. Quoted and flow values may contain indicators.
    private static func inlineScalar(_ raw: String) -> Bool {
        let value = raw.trimmingCharacters(in: .whitespaces)
        guard let first = value.first, first != "#" else { return true }
        if "*&!|>?:%@`".contains(first) { return false }
        var quote: Character?
        var escaped = false
        var brackets: [Character] = []
        var previous: Character = " "
        for char in value {
            defer { previous = char }
            if let active = quote {
                if escaped { escaped = false }
                else if char == "\\" && active == "\"" { escaped = true }
                else if char == active { quote = nil }
                continue
            }
            if char == "#" && previous == " " { break }
            if char == "\"" || char == "'" { quote = char }
            if char == "[" || char == "{" { brackets.append(char) }
            if char == "]" || char == "}" {
                guard brackets.popLast() == (char == "]" ? "[" : "{") else { return false }
            }
        }
        return quote == nil && brackets.isEmpty
    }
}
