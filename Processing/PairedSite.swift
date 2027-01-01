import Foundation
import Security

/// Pairing authorizes access to one private Site. It does not grant recording
/// or upload permission. Upon a new pairing the old setup ceases to match.
struct PairedSite: Codable, Sendable, CustomStringConvertible, CustomReflectable {
    let id: UUID
    let origin: URL
    private let serviceToken: String
    var description: String { "Private WaxJot connection" }
    var customMirror: Mirror { Mirror(self, children: [:]) }
    private static let marker = "waxjot.pairing.install.v1"

    private static var query: [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: (Bundle.main.bundleIdentifier ?? "org.waxjot.recorder") + ".site.v1",
            kSecAttrAccount: "owner",
            kSecAttrSynchronizable: false
        ]
    }

    private var valid: Bool {
        AstraTransport.isValidSite(origin) && AstraTransport.isValidServiceToken(serviceToken)
    }

    @MainActor static func load() throws -> PairedSite? {
        #if DEBUG && targetEnvironment(simulator)
        // Invalid host and empty credential keep this UI fixture offline even
        // if the connection button is pressed. Never persists to Keychain.
        if ProcessInfo.processInfo.arguments.contains("-WaxJotPairingPreview") {
            return PairedSite(id: UUID(), origin: URL(string: "https://audio.waxjot.invalid")!, serviceToken: "")
        }
        #endif
        guard let id = UserDefaults.standard.string(forKey: marker) else { return nil }
        var request = query
        request[kSecReturnData] = true
        request[kSecMatchLimit] = kSecMatchLimitOne
        var value: CFTypeRef?
        let result = SecItemCopyMatching(request as CFDictionary, &value)
        if result == errSecInteractionNotAllowed || result == errSecNotAvailable { throw ProcessingAccessError.locked }
        guard result == errSecSuccess,
              let data = value as? Data, let record = try? JSONDecoder().decode(Self.self, from: data),
              record.valid, record.id.uuidString == id else { throw ProcessingAccessError.storage }
        return record
    }

    @MainActor static func save(origin: URL, serviceToken: String) throws {
        let site = PairedSite(id: UUID(), origin: origin, serviceToken: serviceToken)
        guard site.valid else { throw ProcessingAccessError.site }
        let attributes: [CFString: Any] = [
            kSecValueData: try JSONEncoder().encode(site),
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        var result = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if result == errSecItemNotFound {
            result = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        guard result == errSecSuccess else { throw ProcessingAccessError.storage }
        UserDefaults.standard.set(site.id.uuidString, forKey: marker)
    }

    @MainActor static func disconnect() throws {
        UserDefaults.standard.removeObject(forKey: marker)
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw ProcessingAccessError.storage }
    }

    func transport(audioEffort: ReasoningEffort = .low, transcribe: Bool = false) throws -> AstraTransport {
        guard valid else { throw ProcessingAccessError.site }
        return AstraTransport(site: origin, serviceToken: serviceToken,
                              audioEffort: audioEffort, transcribe: transcribe)
    }
}
