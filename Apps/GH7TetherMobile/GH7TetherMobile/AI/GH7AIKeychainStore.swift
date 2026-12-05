import Foundation
import Security

public struct GH7AIKeychainStore: Sendable {
    public static let service = "com.seven.gh7tether.mobile.ai"
    public init() {}

    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Self.service, kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: false]
    }

    public func key(for configuration: GH7AIConfiguration) throws -> String? {
        guard let account = try GH7AIAssistantService.credentialAccount(for: configuration) else { return nil }
        GH7AIAudit.keychainAccess()
        var request = query(account)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let key = String(data: data, encoding: .utf8) else { throw GH7AIError.keychain }
        return key
    }

    public func save(_ key: String, for configuration: GH7AIConfiguration) throws {
        guard let account = try GH7AIAssistantService.credentialAccount(for: configuration) else { return }
        let query = query(account)
        let attributes: [String: Any] = [
            kSecValueData as String: Data(key.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        GH7AIAudit.keychainAccess()
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            guard SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil) == errSecSuccess
                else { throw GH7AIError.keychain }
        } else if status != errSecSuccess {
            throw GH7AIError.keychain
        }
    }

    public func remove(for configuration: GH7AIConfiguration) throws {
        guard let account = try GH7AIAssistantService.credentialAccount(for: configuration) else { return }
        GH7AIAudit.keychainAccess()
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw GH7AIError.keychain }
    }
}
