import Foundation
import Testing
@testable import Burn

/// The launch guard: Burn starts or restarts the Homebrew service only when the config it reads
/// provably binds to loopback. Synthetic configs in a temporary directory only.
struct CLIProxyListenerConfigTests {
    /// The shape of CLIProxyAPI v8.1.28's `config.example.yaml`, which Homebrew installs as
    /// `etc/cliproxyapi.conf`: an empty `server.host` binds every interface.
    static func homebrewExample(host: String = "\"\"") -> String {
        """
        # Configuration template using the v8 layout.
        config-version: 8

        models:
          catalog: ""
          codex-catalog: ""

        # Listener, TLS, network discovery, and server operation.
        server:
          # Deployment UUID. Leave empty to generate and save one on the first valid startup.
          server-id: ""

          # Server host/interface to bind to. Default is empty ("") to bind all interfaces (IPv4 + IPv6).
          host: \(host)

          # Server port
          port: 8317
          max-request-body-bytes: 0
          response-compression:
            enabled: true
            min-bytes: 1024
          trusted-proxies: []
          # trusted-proxies:
          #   - 127.0.0.1
          tls:
            enable: false
            cert: ""
            key: ""

        # Management API settings
        management:
          allow-remote: false
          secret-key: ""

        access:
          api-keys:
            - "your-api-key-1"

        oauth:
          auth-dir: "~/.cli-proxy-api"

        """
    }

    @Test func homebrewDefaultListensOnEveryInterfaceAndIsRefused() {
        #expect(CLIProxyListenerConfig.parse(Self.homebrewExample()) == nil)
        #expect(CLIProxyListenerConfig.parse(Self.homebrewExample(host: "0.0.0.0")) == nil)
        #expect(CLIProxyListenerConfig.parse(Self.homebrewExample(host: "localhost")) == nil)
        #expect(CLIProxyListenerConfig.parse(Self.homebrewExample(host: "\"192.168.1.4\"")) == nil)
    }

    @Test func explicitLoopbackIsAccepted() {
        #expect(CLIProxyListenerConfig.parse(Self.homebrewExample(host: "\"127.0.0.1\"")) == .standard)
        #expect(CLIProxyListenerConfig.parse(Self.homebrewExample(host: "127.0.0.1 # local only")) == .standard)
        #expect(CLIProxyListenerConfig.parse(Self.homebrewExample(host: "'[::1]'")) == CLIProxyEndpoint(host: .ipv6, port: 8317))
        // Windows line endings and a sequence at its key's indent are plain YAML.
        let crlf = Self.homebrewExample(host: "\"127.0.0.1\"").replacingOccurrences(of: "\n", with: "\r\n")
        #expect(CLIProxyListenerConfig.parse(crlf) == .standard)
        #expect(CLIProxyListenerConfig.parse("server:\n  host: 127.0.0.1\n  port: 9001\napi-keys:\n- \"k\"\n")
                == CLIProxyEndpoint(port: 9001))
        // Legacy layout without `server`.
        #expect(CLIProxyListenerConfig.parse("host: \"127.0.0.1\"\nport: 8400\n") == CLIProxyEndpoint(port: 8400))
    }

    @Test func burnsOwnTemplateIsLoopback() {
        let template = CLIProxySetup.configTemplate(port: 8320, managementKey: "mk-plain", apiKey: "ak")
        #expect(CLIProxyListenerConfig.parse(template) == CLIProxyEndpoint(port: 8320))
        #expect(template.contains("management:\n  allow-remote: false\n  secret-key: \"mk-plain\""))
        #expect(template.contains("oauth:\n  auth-dir: \"~/.cli-proxy-api\""))
        #expect(!template.contains("remote-management"))
        #expect(CLIProxySetup.managementSnippet(key: "mk").hasPrefix("management:\n"))
    }

    @Test func ambiguousOrUnsupportedYAMLIsRefused() {
        let base = "config-version: 8\nserver:\n  host: \"127.0.0.1\"\n  port: 8317\n"
        let refused: [String: String] = [
            "v8 wins over legacy": "host: \"127.0.0.1\"\nport: 8317\nserver:\n  host: \"\"\n",
            "second document": base + "---\nserver:\n  host: \"\"\n",
            "document end": base + "...\n",
            "anchor": "defaults: &d\n  host: \"\"\n" + base,
            "alias": base + "management: *m\n",
            "root merge": base + "<<: {server: {host: \"\"}}\n",
            "server merge": "server:\n  <<: *x\n  host: \"127.0.0.1\"\n  port: 8317\n",
            "flow server": "server: {host: \"127.0.0.1\", port: 8317}\n",
            "duplicate host": "server:\n  host: \"127.0.0.1\"\n  host: \"\"\n  port: 8317\n",
            "duplicate server": base + "server:\n  host: \"\"\n",
            "tab": "server:\n\thost: \"127.0.0.1\"\n  port: 8317\n",
            "tls": base + "  tls:\n    enable: true\n",
            "quoted port": "server:\n  host: \"127.0.0.1\"\n  port: \"8317\"\n",
            "no port": "server:\n  host: \"127.0.0.1\"\n",
            "port out of range": "server:\n  host: \"127.0.0.1\"\n  port: 70000\n",
            "continued scalar": "server:\n  host: 127.0.0.1\n    0.0.0.0\n  port: 8317\n",
            "open quote": "server:\n  host: \"127.0.0.1\n  port: 8317\n",
            "explicit key": "? server\n: {host: \"\"}\n",
            "quoted key": "\"server\":\n  host: \"127.0.0.1\"\n  port: 8317\n",
            "tag": "server: !!map\n  host: \"127.0.0.1\"\n  port: 8317\n",
            "block scalar": "server:\n  host: |\n    127.0.0.1\n  port: 8317\n",
            "other version": "config-version: 9\nserver:\n  host: \"127.0.0.1\"\n  port: 8317\n",
            "indented root": "  server:\n    host: \"127.0.0.1\"\n    port: 8317\n",
            "byte order mark": "\u{FEFF}server:\n  host: \"127.0.0.1\"\n  port: 8317\n",
        ]
        for (name, text) in refused {
            #expect(CLIProxyListenerConfig.parse(text) == nil, "\(name)")
        }
        #expect(CLIProxyListenerConfig.parse(base) == .standard)
    }

    @Test func readsOnlyARegularFileAndLeavesItUntouched() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("burn-listener-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let config = dir.appendingPathComponent("cliproxyapi.conf")
        let text = Self.homebrewExample(host: "\"127.0.0.1\"")
        try text.write(to: config, atomically: true, encoding: .utf8)
        let before = try FileManager.default.attributesOfItem(atPath: config.path)[.modificationDate] as? Date

        #expect(CLIProxyListenerConfig.read(config.path) == .standard)
        #expect(try String(contentsOf: config, encoding: .utf8) == text)
        #expect(try FileManager.default.attributesOfItem(atPath: config.path)[.modificationDate] as? Date == before)

        let link = dir.appendingPathComponent("link.conf")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: config)
        #expect(CLIProxyListenerConfig.read(link.path) == nil)
        #expect(CLIProxyListenerConfig.read(dir.path) == nil)
        #expect(CLIProxyListenerConfig.read(dir.appendingPathComponent("missing.conf").path) == nil)

        let huge = dir.appendingPathComponent("huge.conf")
        try (text + String(repeating: "# padding\n", count: 110_000)).write(to: huge, atomically: true, encoding: .utf8)
        #expect(CLIProxyListenerConfig.read(huge.path) == nil)
    }

    // MARK: Homebrew service guard

    final class Calls: @unchecked Sendable {
        var runs: [[String]] = []
        var verified: [(String, String)] = []
    }

    func service(prefix: URL, verify: Bool, calls: Calls) -> HomebrewCLIProxyService {
        HomebrewCLIProxyService(prefixes: [prefix.path], fileExists: { _ in true },
                                verifyService: { prefix, config in
                                    calls.verified.append((prefix, config))
                                    return verify
                                },
                                runner: { _, args in
                                    calls.runs.append(args)
                                    return 0
                                })
    }

    @Test func startAndRestartRequireAVerifiedLoopbackConfig() async throws {
        let prefix = FileManager.default.temporaryDirectory.appendingPathComponent("burn-brew-\(UUID().uuidString)")
        let etc = prefix.appendingPathComponent("etc")
        try FileManager.default.createDirectory(at: etc, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: prefix) }
        let config = etc.appendingPathComponent("cliproxyapi.conf")
        let original = Self.homebrewExample()
        try original.write(to: config, atomically: true, encoding: .utf8)

        let calls = Calls()
        let brew = service(prefix: prefix, verify: true, calls: calls)
        let install = await brew.detect()
        #expect(install.kind == .homebrew && install.configPath == config.path)

        for command in [CLIProxyServiceCommand.start, .restart] {
            await #expect(throws: CLIProxyServiceError.unverifiedConfig) { try await brew.run(command, on: install) }
        }
        #expect(calls.runs.isEmpty)
        #expect(try String(contentsOf: config, encoding: .utf8) == original)
        #expect(CLIProxyServiceError.unverifiedConfig.errorDescription?.contains("server.host") == true)

        // Stopping never needs the check.
        try await brew.run(.stop, on: install)
        #expect(calls.runs.last?.suffix(3) == ["services", "stop", "cliproxyapi"])

        try Self.homebrewExample(host: "\"127.0.0.1\"").write(to: config, atomically: true, encoding: .utf8)
        let unverified = service(prefix: prefix, verify: false, calls: calls)
        await #expect(throws: CLIProxyServiceError.unverifiedService) { try await unverified.run(.start, on: install) }
        #expect(calls.verified.last?.1 == config.path)
        #expect(calls.runs.count == 1)

        try await brew.run(.restart, on: install)
        #expect(calls.runs.last?.suffix(3) == ["services", "restart", "cliproxyapi"])
    }

    @Test func aBrewOutsideTheKnownPrefixesIsNotStarted() async {
        let calls = Calls()
        let brew = service(prefix: URL(fileURLWithPath: "/nowhere"), verify: true, calls: calls)
        let elsewhere = CLIProxyInstall(kind: .homebrew, brewPath: "/tmp/other/bin/brew", configPath: "/tmp/other/etc/x", configExists: true)
        await #expect(throws: CLIProxyServiceError.unverifiedService) { try await brew.run(.start, on: elsewhere) }
        #expect(calls.runs.isEmpty)
    }
}
