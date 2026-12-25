import Foundation
import Security

protocol SecretStore: Sendable {
    func read() throws -> Data?
    func write(_ data: Data) throws
}

/// One item in the app's own keychain. Never synced or included in backups to other devices.
struct Keychain: SecretStore {
    struct Failure: Error, LocalizedError {
        let status: OSStatus
        var errorDescription: String? {
            "Keychain: \(SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)")"
        }
    }

    let account: String

    private var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "chatgpt-sign-in", kSecAttrAccount: account]
    }

    func read() throws -> Data? {
        var result: CFTypeRef?
        let request = query.merging([kSecReturnData: true]) { $1 }
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Failure(status: status) }
        return result as? Data
    }

    func write(_ data: Data) throws {
        // Readable while locked, because tokens are refreshed during long locked-screen sessions.
        let values: [CFString: Any] = [
            kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(values) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }
}
