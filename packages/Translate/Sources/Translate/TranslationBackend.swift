import Foundation
import Security

public enum TranslationBackend: String, CaseIterable, Hashable {
    case telegram
    case apple
    case google
    case deepl
    case yandex

    public var isExternal: Bool {
        self == .google || self == .deepl || self == .yandex
    }

    public var needsCredential: Bool {
        self == .deepl || self == .yandex
    }

    public var isAvailable: Bool {
        if self == .apple {
            if #available(macOS 26.0, *) { return true }
            return false
        }
        return true
    }

    public static func order(preferred: Self, fallback: Bool, credentials: Set<Self>) -> [Self] {
        guard fallback else { return [preferred] }
        let alternates: [Self] = [.telegram, .google, .deepl, .yandex]
        return [preferred] + alternates.filter { candidate in
            candidate != preferred && (!candidate.needsCredential || credentials.contains(candidate))
        }
    }
}

public enum TranslationProviderSettings {
    public static var preferred: TranslationBackend {
        get { UserDefaults.standard.string(forKey: "fork.translation.provider").flatMap(TranslationBackend.init(rawValue:)) ?? .telegram }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "fork.translation.provider") }
    }

    public static var fallback: Bool {
        get { UserDefaults.standard.bool(forKey: "fork.translation.fallback") }
        set { UserDefaults.standard.set(newValue, forKey: "fork.translation.fallback") }
    }

    public static var translateDraft: Bool {
        get { UserDefaults.standard.bool(forKey: "fork.translation.draft") }
        set { UserDefaults.standard.set(newValue, forKey: "fork.translation.draft") }
    }

    public static var quickTranslate: Bool {
        get { UserDefaults.standard.bool(forKey: "fork.translation.quick") }
        set { UserDefaults.standard.set(newValue, forKey: "fork.translation.quick") }
    }
}

public enum TranslationProviderCredentials {
    public enum Failure: Error {
        case invalidKey
        case unavailable
        case keychain(OSStatus)
    }

    public static func isConfigured(_ backend: TranslationBackend) -> Bool {
        guard let query = query(backend) else { return false }
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    static func read(_ backend: TranslationBackend) -> String? {
        guard var query = query(backend) else { return nil }
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, let value = String(data: data, encoding: .utf8), isValid(value) else { return nil }
        return value
    }

    public static func save(_ value: String, for backend: TranslationBackend) throws {
        guard let query = query(backend) else { throw Failure.unavailable }
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.keychain(status) }
            return
        }
        guard isValid(key) else { throw Failure.invalidKey }
        let values = [kSecValueData as String: Data(key.utf8)]
        let update = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw Failure.keychain(update) }
        var item = query
        item[kSecValueData as String] = values[kSecValueData as String]
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let add = SecItemAdd(item as CFDictionary, nil)
        guard add == errSecSuccess else { throw Failure.keychain(add) }
    }

    private static func query(_ backend: TranslationBackend) -> [String: Any]? {
        guard backend.needsCredential,
              #available(macOS 10.15, *), let id = Bundle.main.bundleIdentifier else { return nil }
        let profile = ProcessInfo.processInfo.environment["TG_ISOLATED_PROFILE"] ?? ""
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: id + ".translation-api",
            kSecAttrAccount as String: "\(profile.utf8.count):\(profile):\(backend.rawValue)",
            kSecAttrSynchronizable as String: false,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    private static func isValid(_ value: String) -> Bool {
        (1 ... 1024).contains(value.utf8.count) && value.utf8.allSatisfy { (0x21 ... 0x7e).contains($0) }
    }
}
