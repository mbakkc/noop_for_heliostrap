import Foundation
import HelioProtocol
import Security

/// The strap's auth key. It never leaves this iPhone, not even in a backup.
enum Keychain {
    private static let query: [CFString: Any] = [
        kSecClass: kSecClassGenericPassword,
        kSecAttrService: "app.helionoop.authkey",
        kSecAttrAccount: "strap",
    ]

    static func load() -> AuthKey? {
        var item: CFTypeRef?
        let search = query.merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 }
        guard SecItemCopyMatching(search as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return AuthKey(String(decoding: data, as: UTF8.self))
    }

    @discardableResult
    static func save(_ key: AuthKey) -> Bool {
        delete()
        // After first unlock, so the app can sign in again while the phone is in a pocket.
        let item = query.merging([
            kSecValueData: Data(key.hex.utf8), kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]) { $1 }
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func delete() { SecItemDelete(query as CFDictionary) }
}
