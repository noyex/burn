import Foundation

/// Failures talking to a local CLIProxyAPI. Messages never carry the management key, tokens or
/// response bodies; `server(_:)` text comes from the proxy's own short `error` field.
enum CLIProxyError: LocalizedError, Equatable, Sendable {
    /// Nothing listens on the address.
    case notRunning
    case timedOut
    case transport(Int)
    /// Something answers, but not CLIProxyAPI.
    case notCLIProxy
    /// A request was about to leave loopback. Cannot happen through `CLIProxyEndpoint`.
    case nonLoopback
    /// The proxy answered with a redirect; it was not followed so the key is not replayed.
    case redirectRefused
    case badResponse
    /// No management key stored for this endpoint.
    case missingKey
    /// The key is malformed (empty, too long, control characters).
    case invalidKey
    /// The proxy rejected the key. Burn stops sending it until the user stores a new one,
    /// because five failures ban the client for 30 minutes.
    case unauthorized
    /// The proxy banned this client's IP after repeated failures, until the time it reported.
    case locked(String)
    /// `management.secret-key` (legacy `remote-management.secret-key`) is empty in the proxy
    /// config, so management is off.
    case managementKeyNotSet
    /// Management routes are absent: no key configured, Home mode, or a build without the v8 API.
    case managementUnavailable
    case forbidden(String)
    case notFound(String)
    /// The config changed since it was read (412) or during the write (409). Read it again.
    case conflict
    case http(Int, String)
    /// The account's provider has no quota reader.
    case quotaUnsupported
    /// The provider rejected the account's token while reading quota (sign in again in the proxy).
    case accountUnauthorized
    case upstream(Int)
    /// The login URL the proxy returned is not the provider's sign-in page.
    case untrustedLoginURL
    case invalidArgument(String)
    case keychain(Int32)
    case secretStoreUnavailable

    var errorDescription: String? {
        switch self {
        case .notRunning: "CLIProxyAPI is not running"
        case .timedOut: "CLIProxyAPI did not answer in time"
        case .transport(let code): "Connection to CLIProxyAPI failed (\(code))"
        case .notCLIProxy: "The service on this port is not CLIProxyAPI"
        case .nonLoopback: "Only CLIProxyAPI on this Mac is supported"
        case .redirectRefused: "CLIProxyAPI answered with a redirect, which Burn does not follow"
        case .badResponse: "Unexpected response from CLIProxyAPI"
        case .missingKey: "Add the CLIProxyAPI management key"
        case .invalidKey: "That management key is not valid"
        case .unauthorized: "CLIProxyAPI rejected the management key"
        case .locked(let message): message
        case .managementKeyNotSet: "Set a management key in the CLIProxyAPI config first"
        case .managementUnavailable: "CLIProxyAPI management is turned off"
        case .forbidden(let message): message
        case .notFound(let message): message
        case .conflict: "CLIProxyAPI settings changed meanwhile, try again"
        case .http(let code, let message): message.isEmpty ? "CLIProxyAPI request failed (\(code))" : message
        case .quotaUnsupported: "No limits available for this account"
        case .accountUnauthorized: "Sign in to this account again"
        case .upstream(let code): "Provider request failed (\(code))"
        case .untrustedLoginURL: "CLIProxyAPI returned an unexpected sign-in address"
        case .invalidArgument(let message): message
        case .keychain(let status): "Keychain error (\(status))"
        case .secretStoreUnavailable: "No secure storage available"
        }
    }

    /// The proxy's short `error` text, trimmed and capped so a hostile body cannot flood the UI.
    static func serverMessage(_ body: Data) -> String {
        guard let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let text = obj["error"] as? String
        else { return "" }
        let clean = text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        return String(String.UnicodeScalarView(clean)).trimmingCharacters(in: .whitespaces).prefix(160).description
    }
}
