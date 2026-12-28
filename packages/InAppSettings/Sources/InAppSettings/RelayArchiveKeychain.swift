import Foundation
#if canImport(Security)
import Security
#endif

public struct RelayArchiveConfiguration: Codable {
    public let origin: URL
    public let token: String

    fileprivate init(origin: URL, token: String) {
        self.origin = origin
        self.token = token
    }
}

public enum RelayArchiveKeychain {
    public enum Failure: Error {
        case invalidOrigin
        case invalidToken
        case unavailable
        case unreadable
        case keychain(Int32)
    }

    public static func canonicalOrigin(_ text: String) -> URL? {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, input.utf8.count <= 1024,
              input.unicodeScalars.allSatisfy({ !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.controlCharacters.contains($0) }),
              var components = URLComponents(string: input),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.percentEncodedPath.isEmpty || components.percentEncodedPath == "/",
              components.port.map({ (1 ... 65535).contains($0) }) ?? true
        else { return nil }
        components.scheme = "https"
        components.host = host.lowercased()
        if components.port == 443 {
            components.port = nil
        }
        components.path = ""
        return components.url
    }

    private static func validToken(_ token: String) -> Bool {
        return !token.isEmpty && token.utf8.count <= 512 &&
            token.utf8.allSatisfy { (0x21 ... 0x7e).contains($0) }
    }

    #if canImport(Security)
    public static func containsConfiguration(recordID: Int64, userID: Int64) throws -> Bool {
        let query = try key(recordID: recordID, userID: userID)
        let status = SecItemCopyMatching(query as CFDictionary, nil)
        switch status {
        case errSecSuccess: return true
        case errSecItemNotFound: return false
        default: throw Failure.keychain(status)
        }
    }

    public static func configuration(recordID: Int64, userID: Int64) throws -> RelayArchiveConfiguration? {
        var query = try key(recordID: recordID, userID: userID)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else { throw Failure.keychain(status) }
        guard let data = result as? Data, data.count <= 4096,
              let record = try? JSONDecoder().decode(RelayArchiveConfiguration.self, from: data),
              canonicalOrigin(record.origin.absoluteString) == record.origin,
              validToken(record.token)
        else { throw Failure.unreadable }
        return record
    }

    public static func save(recordID: Int64, userID: Int64, originText: String, token: String) throws {
        guard let origin = canonicalOrigin(originText) else { throw Failure.invalidOrigin }
        guard validToken(token) else { throw Failure.invalidToken }
        let query = try key(recordID: recordID, userID: userID)
        let data = try JSONEncoder().encode(RelayArchiveConfiguration(origin: origin, token: token))
        let update = [kSecValueData as String: data]
        let updateStatus = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        guard updateStatus == errSecItemNotFound else { throw Failure.keychain(updateStatus) }
        var newItem = query
        newItem[kSecValueData as String] = data
        newItem[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(newItem as CFDictionary, nil)
        guard status == errSecSuccess else { throw Failure.keychain(status) }
    }

    public static func remove(recordID: Int64, userID: Int64) throws {
        let status = try SecItemDelete(key(recordID: recordID, userID: userID) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.keychain(status) }
    }

    private static func key(recordID: Int64, userID: Int64) throws -> [String: Any] {
        guard #available(macOS 10.15, *), let bundleID = Bundle.main.bundleIdentifier, userID > 0 else {
            throw Failure.unavailable
        }
        let profile = ProcessInfo.processInfo.environment["TG_ISOLATED_PROFILE"] ?? ""
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: bundleID + ".archive-relay",
            kSecAttrAccount as String: "\(profile.utf8.count):\(profile):\(recordID):\(userID)",
            kSecAttrSynchronizable as String: false,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }
    #else
    public static func containsConfiguration(recordID: Int64, userID: Int64) throws -> Bool { throw Failure.unavailable }
    public static func configuration(recordID: Int64, userID: Int64) throws -> RelayArchiveConfiguration? { throw Failure.unavailable }
    public static func save(recordID: Int64, userID: Int64, originText: String, token: String) throws { throw Failure.unavailable }
    public static func remove(recordID: Int64, userID: Int64) throws { throw Failure.unavailable }
    #endif
}
