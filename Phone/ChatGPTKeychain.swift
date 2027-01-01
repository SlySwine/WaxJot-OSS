import Foundation
import Security

protocol ChatGPTStorage {
    func read() throws -> Data?
    func write(_ data: Data) throws
}

/// One atomic update for the selected session, its permission set and any
/// rotated refresh token. No group, synchronizable items or file fallback.
struct ChatGPTKeychain: ChatGPTStorage {
    // An app deletion can leave Keychain entries behind. A fresh installation
    // has no matching marker and must establish its own connection.
    private let markerKey = "waxjot.chatgpt.install.v1"
    private struct Host: Decodable { let host: String }

    private var query: [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: (Bundle.main.bundleIdentifier ?? "org.waxjot.recorder") + ".chatgpt.v1",
            kSecAttrAccount: "registrations",
            kSecAttrSynchronizable: false
        ]
    }

    func read() throws -> Data? {
        guard let marker = UserDefaults.standard.string(forKey: markerKey) else { return nil }
        var lookup = query
        lookup[kSecReturnData] = true
        lookup[kSecMatchLimit] = kSecMatchLimitOne
        var value: CFTypeRef?
        let result = SecItemCopyMatching(lookup as CFDictionary, &value)
        if result == errSecItemNotFound { return nil }
        guard result == errSecSuccess, let data = value as? Data else { throw ChatGPTSignInError.storage }
        guard try JSONDecoder().decode(Host.self, from: data).host == marker else { return nil }
        return data
    }

    func write(_ data: Data) throws {
        let marker = try JSONDecoder().decode(Host.self, from: data).host
        let attributes: [CFString: Any] = [
            kSecValueData: data,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        var result = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if result == errSecItemNotFound {
            let entry = query.merging(attributes) { _, new in new }
            result = SecItemAdd(entry as CFDictionary, nil)
        }
        guard result == errSecSuccess else { throw ChatGPTSignInError.storage }
        UserDefaults.standard.set(marker, forKey: markerKey)
    }
}

struct ChatGPTRegistration: Codable, Identifiable, ChatGPTPrivateValue {
    let id: UUID
    let number: Int
    let client: String
    let subject: String
    var email: String?
    var grant: ChatGPTGrant?
    var welcomed = false

    var label: String {
        let suffix = "Account \(number)"
        guard let email, !email.isEmpty else { return suffix }
        return "\(email) · \(suffix)"
    }
}

struct ChatGPTDevice: Codable, ChatGPTPrivateValue {
    let host: String
    var profiles: [ChatGPTRegistration] = []
    var selected: UUID?
    var session: UUID?
    var signingOut: UUID?

    var active: ChatGPTRegistration? { profiles.first { $0.id == selected } }

    mutating func clear(_ registration: UUID) {
        if let index = profiles.firstIndex(where: { $0.id == registration }) {
            profiles[index].grant = nil
        }
        if selected == registration {
            selected = nil
            session = nil
        }
    }
}
