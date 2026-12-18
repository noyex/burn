import Foundation
import Security

/// How CLIProxyAPI is installed on this Mac, judged from files only: nothing is run to find out.
struct CLIProxyInstall: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// Homebrew formula installed: Burn can start, stop and restart its service.
        case homebrew
        /// Homebrew is there but the formula is not: Burn can install it when the user asks.
        case homebrewAvailable
        /// No Homebrew: the user installs and runs CLIProxyAPI themselves.
        case manual
    }

    var kind: Kind
    var brewPath: String?
    /// Where the Homebrew service reads its config.
    var configPath: String?
    var configExists = false

    static let manual = CLIProxyInstall(kind: .manual)
}

enum CLIProxyServiceCommand: String, CaseIterable, Sendable {
    case install, start, stop, restart

    var title: String {
        switch self {
        case .install: "Install"
        case .start: "Start"
        case .stop: "Stop"
        case .restart: "Restart"
        }
    }
}

protocol CLIProxyServiceControl: Sendable {
    func detect() async -> CLIProxyInstall
    func run(_ command: CLIProxyServiceCommand, on install: CLIProxyInstall) async throws
}

enum CLIProxyServiceError: LocalizedError, Equatable {
    case unsupported
    case unverifiedConfig
    case unverifiedService
    case failed(CLIProxyServiceCommand, Int32)

    var errorDescription: String? {
        switch self {
        case .unsupported: "Burn can only manage a Homebrew install of CLIProxyAPI"
        case .unverifiedConfig:
            "Set server.host to \"127.0.0.1\" and server.port to a valid port in the Homebrew config. Use a single YAML document with TLS off."
        case .unverifiedService:
            "Burn could not verify the local config used by this Homebrew service. Use CLIProxyAPI v8 with its default Homebrew config path."
        case .failed(let command, let status): "\(command.title) failed (Homebrew exit \(status))"
        }
    }
}

/// The Homebrew formula and its `brew services` launch agent.
struct HomebrewCLIProxyService: CLIProxyServiceControl {
    static let formula = "cliproxyapi"
    static let prefixes = ["/opt/homebrew", "/usr/local"]

    var prefixes = Self.prefixes
    var fileExists: @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    var listener: @Sendable (String) -> CLIProxyEndpoint? = { CLIProxyListenerConfig.read($0) }
    var verifyService: @Sendable (String, String) async -> Bool = { prefix, config in
        await Self.verifyHomebrewService(prefix: prefix, config: config)
    }
    var runner: @Sendable (String, [String]) async throws -> Int32 = { path, args in
        try await runProcess(path, args, timeout: 900).status
    }

    func detect() async -> CLIProxyInstall {
        var available: CLIProxyInstall?
        for prefix in prefixes {
            let brew = prefix + "/bin/brew"
            guard fileExists(brew) else { continue }
            let config = prefix + "/etc/cliproxyapi.conf"
            let installed = fileExists(prefix + "/opt/\(Self.formula)")
            let detected = CLIProxyInstall(kind: installed ? .homebrew : .homebrewAvailable,
                                           brewPath: brew, configPath: config, configExists: fileExists(config))
            if installed { return detected }
            if available == nil { available = detected }
        }
        return available ?? .manual
    }

    static func arguments(_ command: CLIProxyServiceCommand) -> [String] {
        switch command {
        case .install: ["install", formula]
        case .start, .stop, .restart: ["services", command.rawValue, formula]
        }
    }

    func run(_ command: CLIProxyServiceCommand, on install: CLIProxyInstall) async throws {
        guard let brew = install.brewPath,
              command == .install ? install.kind != .manual : install.kind == .homebrew
        else { throw CLIProxyServiceError.unsupported }
        if command == .start || command == .restart {
            guard let prefix = prefixes.first(where: { brew == $0 + "/bin/brew" }) else {
                throw CLIProxyServiceError.unverifiedService
            }
            let config = prefix + "/etc/cliproxyapi.conf"
            guard listener(config) != nil else { throw CLIProxyServiceError.unverifiedConfig }
            guard await verifyService(prefix, config) else { throw CLIProxyServiceError.unverifiedService }
            guard listener(config) != nil else { throw CLIProxyServiceError.unverifiedConfig }
        }
        // A GUI app has a bare PATH; brew needs its own bin first. No auto-update: the user asked
        // for one formula, not a Homebrew upgrade.
        let bin = (brew as NSString).deletingLastPathComponent
        let env = ["PATH=\(bin):/usr/bin:/bin:/usr/sbin:/sbin", "HOMEBREW_NO_AUTO_UPDATE=1", "HOMEBREW_NO_ENV_HINTS=1"]
        let status = try await runner("/usr/bin/env", env + [brew] + Self.arguments(command))
        guard status == 0 else { throw CLIProxyServiceError.failed(command, status) }
    }

    private static func verifyHomebrewService(prefix: String, config: String) async -> Bool {
        // The formula's service runs this binary with no arguments. Its -config default is
        // compiled in by Homebrew. Inspect help with plugin bootstrap pointed away from user data.
        let binary = prefix + "/opt/cliproxyapi/bin/cliproxyapi"
        guard let help = try? await runProcess(binary, ["-config", "/dev/null", "-h"], timeout: 5, includingStderr: true),
              help.status == 0, let output = String(data: help.stdout, encoding: .utf8),
              output.contains(/CLIProxyAPI Version: v?8\.[0-9]+\.[0-9]+,/),
              output.contains("(default \(config))")
        else { return false }

        // The upstream binary can select a config from another store through its service
        // environment or a .env in launchd's default working directory.
        let overrideKeys = ["HOME_JWT", "PGSTORE_DSN", "GITSTORE_GIT_URL", "OBJECTSTORE_ENDPOINT", "DEPLOY"]
        guard !FileManager.default.fileExists(atPath: "/.env") else { return false }
        for name in overrideKeys {
            for key in [name, name.lowercased()] {
                guard let result = try? await runProcess("/bin/launchctl", ["getenv", key], timeout: 2),
                      result.status == 0 || result.status == 1,
                      result.stdout.isEmpty else { return false }
            }
        }
        return true
    }
}

/// First-run help: a management key and, only where no config exists yet, a config file.
enum CLIProxySetup {
    static let releasesURL = URL(string: "https://github.com/router-for-me/CLIProxyAPI/releases")!
    static let installCommand = "brew install cliproxyapi"

    struct ClientGuide: Identifiable, Equatable, Sendable {
        let id: String
        let title: String
        let note: String
        let snippet: String
    }

    /// Copyable loopback setup for tools that route through CLIProxyAPI.
    static func clientGuides(endpoint: CLIProxyEndpoint?) -> [ClientGuide] {
        let base = (endpoint ?? CLIProxyEndpoint(port: CLIProxyEndpoint.defaultPort)!).baseURL.absoluteString
        return [
            ClientGuide(
                id: "t3",
                title: "T3 Code",
                note: "Point the provider base URL to your local proxy and paste an entry from api-keys in your config.",
                snippet: "\(base)/v1"
            ),
            ClientGuide(
                id: "claude",
                title: "Claude Code",
                note: "Set before running claude (replace YOUR_KEY with a value from api-keys):",
                snippet: "ANTHROPIC_BASE_URL=\(base) ANTHROPIC_AUTH_TOKEN=YOUR_KEY claude"
            ),
            ClientGuide(
                id: "codex",
                title: "Codex CLI",
                note: "Set before running codex (replace YOUR_KEY with a value from api-keys):",
                snippet: "OPENAI_BASE_URL=\(base)/v1 OPENAI_API_KEY=YOUR_KEY codex"
            ),
        ]
    }

    /// 32 random bytes, base64url. Used for a new management key or client API key.
    static func generateKey() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            var rng = SystemRandomNumberGenerator()
            bytes = bytes.map { _ in UInt8.random(in: .min ... .max, using: &rng) }
        }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// What to set in an existing config by hand (v8 layout; edit the `management` block if the
    /// file has one). CLIProxyAPI replaces the key with a bcrypt hash when it starts, so Burn
    /// stores the key itself, never the hash.
    static func managementSnippet(key: String) -> String {
        "management:\n  allow-remote: false\n  secret-key: \"\(key)\""
    }

    /// A minimal config: loopback only, management on with `managementKey`, one client key.
    static func configTemplate(port: Int, managementKey: String, apiKey: String) -> String {
        """
        # Created by Burn. CLIProxyAPI reads this file when it starts; edit it freely.
        config-version: 8
        server:
          host: "127.0.0.1"
          port: \(port)
        oauth:
          auth-dir: "~/.cli-proxy-api"
        management:
          allow-remote: false
          secret-key: "\(managementKey)"
        # Clients (Claude Code, Codex, T3 Code) send one of these as their API key.
        access:
          api-keys:
            - "\(apiKey)"

        """
    }

    enum ConfigError: LocalizedError, Equatable {
        case exists
        case failed(Int32)

        var errorDescription: String? {
            switch self {
            case .exists: "A config already exists, Burn leaves it as it is"
            case .failed(let code): "Could not create the config (\(code))"
            }
        }
    }

    /// Writes `contents` to `path` only if nothing is there: `O_EXCL` makes the check and the
    /// create one step, so an existing config (or one created meanwhile) is never replaced.
    static func createConfig(at path: String, contents: String) throws {
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        if fd < 0 { throw errno == EEXIST ? ConfigError.exists : ConfigError.failed(errno) }
        defer { close(fd) }
        let data = Array(contents.utf8)
        let written = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        guard written == data.count else {
            let code = errno
            // Only the file just created here goes: a half-written config would not start.
            unlink(path)
            throw ConfigError.failed(code)
        }
    }
}
