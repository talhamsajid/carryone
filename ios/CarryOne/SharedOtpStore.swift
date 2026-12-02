import Foundation
import Security

struct CachedOtp: Codable, Identifiable, Equatable {
    let id: String
    let code: String
    let sender: String
    let carrier: String
    let timestampMs: Int64
}

enum SharedOtpStore {
    static let accessGroup: String = {
        let prefix = (Bundle.main.object(forInfoDictionaryKey: "CarryOneAppIdentifierPrefix") as? String) ?? ""
        let suffix = (Bundle.main.object(forInfoDictionaryKey: "CarryOneSharedGroupSuffix") as? String) ?? "app.carryone.ios.shared"
        return "\(prefix)\(suffix)"
    }()
    private static let otpService = "app.carryone.shared.otps"
    private static let otpAccount = "recent_otps"
    private static let cfgService = "app.carryone.shared.firebase"
    private static let cfgAccount = "owner_config"

    static func saveRecentOtps(_ otps: [CachedOtp]) {
        let capped = Array(otps.prefix(10))
        guard let data = try? JSONEncoder().encode(capped) else { return }
        write(data: data, service: otpService, account: otpAccount)
    }

    static func loadRecentOtps() -> [CachedOtp] {
        guard let data = read(service: otpService, account: otpAccount),
              let decoded = try? JSONDecoder().decode([CachedOtp].self, from: data) else {
            return []
        }
        return decoded.sorted { $0.timestampMs > $1.timestampMs }
    }

    static func saveSharedFirebaseConfig(_ cfg: FirebaseConfig) {
        guard cfg.isValid, let data = try? JSONEncoder().encode(cfg) else { return }
        write(data: data, service: cfgService, account: cfgAccount)
    }

    static func loadSharedFirebaseConfig() -> FirebaseConfig? {
        guard let data = read(service: cfgService, account: cfgAccount),
              let cfg = try? JSONDecoder().decode(FirebaseConfig.self, from: data),
              cfg.isValid else {
            return nil
        }
        return cfg
    }

    static func clearAll() {
        delete(service: otpService, account: otpAccount)
        delete(service: cfgService, account: cfgAccount)
    }

    private static func write(data: Data, service: String, account: String) {
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessGroup as String: accessGroup,
        ]
        SecItemDelete(baseQuery as CFDictionary)

        var addQuery = baseQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(addQuery as CFDictionary, nil)
    }

    private static func read(service: String, account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessGroup as String: accessGroup,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess else { return nil }
        return item as? Data
    }

    private static func delete(service: String, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessGroup as String: accessGroup,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
