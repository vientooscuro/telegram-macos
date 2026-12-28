import Foundation
#if canImport(Darwin)
import Darwin
#endif

public final class ApiEnvironment {
    public enum ProfileBootstrapStatus: Equatable {
        case unconfigured
        case pinned(String)
        case environment(String)
        case invalid
    }

    public static var apiId:Int32 {
        return Int32(ProcessInfo.processInfo.environment["TELEGRAM_API_ID"] ?? "") ?? 9
    }
    public static var apiHash:String {
        return ProcessInfo.processInfo.environment["TELEGRAM_API_HASH"] ?? "3975f648bb682ee889f35483bc618d1c"
    }

    public static var bundleId: String {
        return "com.vientooscuro.telegrammac"
    }
    public static var teamId: String {
        return "XTPJK8U436"
    }

    public static var ownFolder: URL?

    public static var containerURL: URL? {
        guard profileBootstrapStatus != .invalid, let groupURL = legacyContainerURL else { return nil }
        if case let .pinned(profile) = profileBootstrapStatus {
            return pinnedContainerURL(groupURL: groupURL, profile: profile)
        }
        let containerUrl = groupURL.appendingPathComponent(prefix)
        try? FileManager.default.createDirectory(at: containerUrl, withIntermediateDirectories: true, attributes: nil)
        return containerUrl
    }
    public static var logsURL: URL? { (ownFolder ?? legacyContainerURL?.appendingPathComponent(prefix)).map { Self.logsURL(in: $0) } }
    public static func logsURL(in folder: URL) -> URL { folder.appendingPathComponent("logs") }

    public static func migrate() {
        if profileBootstrapStatus == .invalid || isolatedTestProfile != nil {
            return
        }
        if let containerURL = containerURL, let legacy = legacyContainerURL {
            migrateLegacyContents(legacy: legacy, container: containerURL)
        }
    }

    static func migrateLegacyContents(legacy: URL, container: URL) {
        if let sequence = FileManager.default.enumerator(atPath: legacy.path) {
            let contents = try? FileManager.default.contentsOfDirectory(at: container, includingPropertiesForKeys: nil, options: [])
            if let contents = contents, !contents.isEmpty {
                return
            }
            for value in sequence {
                if let value = value as? String {
                    if !prefixList.contains(value) && !value.hasPrefix("debug-") && !value.hasPrefix(".profile-lifetime-") {
                        try? FileManager.default.moveItem(at: legacy.appendingPathComponent(value), to: container.appendingPathComponent(value))
                    }
                }
            }
        }
    }

    public static var legacyContainerURL: URL? {
        if let ownFolder { return ownFolder }
        return groupContainerQueue.sync {
            if let resolvedGroupContainer { return resolvedGroupContainer }
            #if canImport(Darwin)
            resolvedGroupContainer = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
            #else
            resolvedGroupContainer = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.appendingPathComponent(group, isDirectory: true)
            #endif
            return resolvedGroupContainer
        }
    }

    private static let groupContainerQueue = DispatchQueue(label: "org.telegram.group-container")
    private static var resolvedGroupContainer: URL?

    public static var group: String {
        return teamId + "." + bundleId
    }

    public static func appData(certificateDigest: String?) -> Data {
        let dict:[String: String] = ["bundleId": bundleId, "data": certificateDigest ?? ""]
        return try! JSONSerialization.data(withJSONObject: dict, options: [])
    }
    public static var language: String {
        return "macos"
    }

    private static func validProfile(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 32 else {
            return false
        }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-")
        return value.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    static func pinnedContainerURL(groupURL: URL, profile: String) -> URL? {
        #if canImport(Darwin)
        guard validProfile(profile) else { return nil }
        let root = groupURL.appendingPathComponent("debug-" + profile, isDirectory: true)
        func validDirectory(_ url: URL) -> Bool {
            var information = stat()
            guard lstat(url.path, &information) == 0 else { return false }
            return information.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) && information.st_uid == getuid() && information.st_mode & 0o022 == 0
        }
        guard validDirectory(groupURL), validDirectory(root) else { return nil }
        return root
        #else
        return nil
        #endif
    }

    public static var reusesExistingProfile: Bool {
        return Bundle.main.infoDictionary?["TELEGRAM_RECOVERY_PROFILE"] != nil || Bundle.main.infoDictionary?["TELEGRAM_RECOVERY_NAMESPACE"] != nil
    }

    public static var profileBootstrapStatus: ProfileBootstrapStatus {
        if reusesExistingProfile {
            return .invalid
        }
        if let raw = Bundle.main.object(forInfoDictionaryKey: "TELEGRAM_RELEASE_PROFILE") {
            guard let profile = raw as? String else { return .invalid }
            if !profile.isEmpty {
                guard Configuration.value(for: .source) == "STABLE", validProfile(profile), !reusesExistingProfile else { return .invalid }
                if let environmentProfile = ProcessInfo.processInfo.environment["TG_ISOLATED_PROFILE"], !environmentProfile.isEmpty, environmentProfile != profile { return .invalid }
                return .pinned(profile)
            }
        }
        guard Configuration.value(for: .source) == "DEBUG" else { return .unconfigured }
        func environmentStatus() -> ProfileBootstrapStatus {
            guard let profile = ProcessInfo.processInfo.environment["TG_ISOLATED_PROFILE"], validProfile(profile) else { return .unconfigured }
            return .environment(profile)
        }
        guard let raw = Bundle.main.object(forInfoDictionaryKey: "TELEGRAM_BOOTSTRAP_PROFILE") else { return environmentStatus() }
        guard let profile = raw as? String else { return .invalid }
        if profile.isEmpty { return environmentStatus() }
        guard validProfile(profile) else { return .invalid }
        if let environmentProfile = ProcessInfo.processInfo.environment["TG_ISOLATED_PROFILE"], !environmentProfile.isEmpty, environmentProfile != profile {
            return .invalid
        }
        return .pinned(profile)
    }

    public static var isolatedTestProfile: String? {
        switch profileBootstrapStatus {
        case let .pinned(profile): return profile
        case let .environment(profile): return profile
        case .invalid: return nil
        case .unconfigured: break
        }
        guard Configuration.value(for: .source) == "DEBUG", let value = ProcessInfo.processInfo.environment["TG_ISOLATED_PROFILE"], validProfile(value) else {
            return nil
        }
        return value
    }

    public static var releaseDirectProfile: String? {
        guard case let .pinned(profile) = profileBootstrapStatus,
              Configuration.value(for: .source) == "STABLE" || (Configuration.value(for: .source) == "DEBUG" && profile == "local-prod") else { return nil }
        return profile
    }

    public static func removeFreshLoginFolders() {
        guard profileBootstrapStatus == .unconfigured, let legacy = legacyContainerURL else {
            return
        }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: legacy.path)) ?? []
        for name in names where name.hasPrefix("debug-fresh") {
            try? FileManager.default.removeItem(at: legacy.appendingPathComponent(name))
        }
    }

    public static var keychainScope: String? {
        if profileBootstrapStatus == .invalid { return "!invalid-bootstrap-profile!" }
        let prefix = ApiEnvironment.prefix
        return prefix == "debug" || prefix.hasPrefix("debug-") ? prefix : nil
    }

    public static var prefixList:[String] {
        return ["debug", "stable", "appstore", "beta"]
    }

    public static var prefix: String {
        if profileBootstrapStatus == .invalid { return "!invalid-bootstrap-profile!" }
        if Configuration.value(for: .source) == "STABLE", case let .pinned(profile) = profileBootstrapStatus { return "debug-" + profile }
        switch Configuration.value(for: .source) {
        case "DEBUG": return isolatedTestProfile.map { "debug-" + $0 } ?? "debug"
        case "STABLE": return "stable"
        case "APP_STORE": return "appstore"
        default: return "beta"
        }
    }

    public static var version: String {
        let suffix = Configuration.value(for: .source) ?? "DEBUG"
        let shortVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] ?? ""
        return "\(shortVersion) \(suffix)"
    }
}
