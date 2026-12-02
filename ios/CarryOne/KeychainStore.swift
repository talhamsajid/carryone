import Foundation
import Security

enum KeychainStoreError: Error {
    case encodingFailed
    case status(OSStatus)
}

enum KeychainStore {
    private static let service = "app.carryone.firebase"
    private static let account = "owner_config"
    private static let bootstrapFilename = "firebase_bootstrap.json"

    static func loadOrProvision() -> FirebaseConfig? {
        if let provisioned = consumeBootstrapIfPresent() {
            return provisioned
        }
        if let local = loadFromKeychain() {
            SharedOtpStore.saveSharedFirebaseConfig(local)
            return local
        }
        return SharedOtpStore.loadSharedFirebaseConfig()
    }

    private static func consumeBootstrapIfPresent() -> FirebaseConfig? {
        guard let docsUrl = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return nil
        }
        let fileUrl = docsUrl.appendingPathComponent(bootstrapFilename)
        guard FileManager.default.fileExists(atPath: fileUrl.path),
              let data = try? Data(contentsOf: fileUrl) else {
            return nil
        }
        let parsed = try? JSONDecoder().decode(FirebaseConfig.self, from: data)
        if let cfg = parsed, cfg.isValid {
            do {
                try save(cfg)
            } catch {
                SharedOtpStore.saveSharedFirebaseConfig(cfg)
                return cfg
            }
        }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: fileUrl.path),
           let size = attrs[.size] as? Int,
           size > 0,
           size < 16384 {
            try? Data(repeating: 0, count: size).write(to: fileUrl, options: .atomic)
        }
        try? FileManager.default.removeItem(at: fileUrl)
        return (parsed?.isValid == true) ? parsed : nil
    }

    static func loadFromKeychain() -> FirebaseConfig? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else {
            return SharedOtpStore.loadSharedFirebaseConfig()
        }
        guard let cfg = try? JSONDecoder().decode(FirebaseConfig.self, from: data), cfg.isValid else {
            return nil
        }
        return cfg
    }

    static func save(_ config: FirebaseConfig) throws {
        guard let data = try? JSONEncoder().encode(config) else {
            throw KeychainStoreError.encodingFailed
        }
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(baseQuery as CFDictionary)

        // AfterFirstUnlock allows SSE token refreshes while iPhone sits locked.
        var addQuery = baseQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw KeychainStoreError.status(status)
        }
        SharedOtpStore.saveSharedFirebaseConfig(config)
    }

    static func clear() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        SharedOtpStore.clearAll()
    }
}
