#if os(macOS)
import Foundation
import Security
import Voice

/// The owner's voice template in the login Keychain, readable only on this Mac while it is
/// unlocked and never synced. The enrollment audio itself is never stored.
public final class KeychainTemplateStore: SpeakerTemplateStore {
    private let service: String
    private let account: String

    public init(service: String = "ai.tonystark.voice", account: String = "owner-template") {
        self.service = service; self.account = account
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    public func load() throws -> SpeakerTemplate? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw KeychainError(status: status) }
        return try TemplateCoding.decode(data)
    }

    public func save(_ template: SpeakerTemplate) throws {
        let data = try TemplateCoding.encode(template)
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        item[kSecAttrSynchronizable as String] = false
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    public func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }
}

public struct KeychainError: Error, Equatable {
    public var status: OSStatus
}
#endif
