import Foundation
import PlatformKit
import Security

/// Keeps each install's tokens in the Keychain, readable only on this device
/// once it has been unlocked.
struct KeychainTokenStore: TokenStore {
    private let service = "dev.platform.agents.tokens"

    private func query(_ host: PlatformHost) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: host.baseURL.absoluteString,
        ]
    }

    func load(host: PlatformHost) -> TokenSet? {
        var query = query(host)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
            let data = result as? Data
        else { return nil }
        return try? JSONDecoder().decode(TokenSet.self, from: data)
    }

    func save(_ tokens: TokenSet, host: PlatformHost) {
        guard let data = try? JSONEncoder().encode(tokens) else { return }
        SecItemDelete(query(host) as CFDictionary)
        var item = query(host)
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }

    func clear(host: PlatformHost) {
        SecItemDelete(query(host) as CFDictionary)
    }
}
