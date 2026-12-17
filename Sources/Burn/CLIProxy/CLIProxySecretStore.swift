import Foundation
import Security

/// Holds the CLIProxyAPI management key, one per endpoint. The key is never written to
/// settings, logs or files.
protocol CLIProxySecretStore: Sendable {
    func managementKey(for endpoint: CLIProxyEndpoint) throws -> String?
    func setManagementKey(_ key: String, for endpoint: CLIProxyEndpoint) throws
    func removeManagementKey(for endpoint: CLIProxyEndpoint) throws
}

enum CLIProxyManagementKey {
    /// Trims the key and rejects values that could not be a key or could break the header
    /// (control characters, CR/LF).
    static func validated(_ raw: String) throws -> String {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.utf8.count <= 1024,
              !key.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { throw CLIProxyError.invalidKey }
        return key
    }
}

/// macOS Keychain generic password, readable only while the Mac is unlocked and never synced.
struct KeychainCLIProxySecretStore: CLIProxySecretStore {
    static let service = "Burn CLIProxyAPI management key"

    let service: String

    init(service: String = Self.service) { self.service = service }

    private func query(_ endpoint: CLIProxyEndpoint) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: endpoint.secretAccount,
        ]
    }

    func managementKey(for endpoint: CLIProxyEndpoint) throws -> String? {
        var q = query(endpoint)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw CLIProxyError.keychain(status) }
        guard let data = item as? Data, let key = String(data: data, encoding: .utf8) else { return nil }
        return key
    }

    func setManagementKey(_ key: String, for endpoint: CLIProxyEndpoint) throws {
        let data = Data(try CLIProxyManagementKey.validated(key).utf8)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecAttrLabel as String: "Burn: CLIProxyAPI \(endpoint)",
        ]
        let status = SecItemUpdate(query(endpoint) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let add = query(endpoint).merging(attributes) { _, new in new }
            let added = SecItemAdd(add as CFDictionary, nil)
            guard added == errSecSuccess else { throw CLIProxyError.keychain(added) }
        } else if status != errSecSuccess {
            throw CLIProxyError.keychain(status)
        }
    }

    func removeManagementKey(for endpoint: CLIProxyEndpoint) throws {
        let status = SecItemDelete(query(endpoint) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw CLIProxyError.keychain(status) }
    }
}
