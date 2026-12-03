import AppKit
import DocumentXPC
import Foundation
import LoomCore
import LoomTelegram
import LoomUI
import Security
import SwiftSignalKit

private struct ForkUpdatesPreferences {
    private let defaults = UserDefaults.standard
    var automatically: Bool {
        get { defaults.bool(forKey: "ForkMacUpdates.automatic") }
        nonmutating set { defaults.set(newValue, forKey: "ForkMacUpdates.automatic") }
    }
    var prereleases: Bool {
        get { defaults.object(forKey: "ForkMacUpdates.prereleases") as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: "ForkMacUpdates.prereleases") }
    }
    var revision: Int {
        get { defaults.integer(forKey: "ForkMacUpdates.revision") }
        nonmutating set { defaults.set(newValue, forKey: "ForkMacUpdates.revision") }
    }
    var lastAttempt: TimeInterval {
        get { defaults.double(forKey: "ForkMacUpdates.lastAttempt") }
        nonmutating set { defaults.set(newValue, forKey: "ForkMacUpdates.lastAttempt") }
    }
    var lastCheck: TimeInterval {
        get { defaults.double(forKey: "ForkMacUpdates.lastCheck") }
        nonmutating set { defaults.set(newValue, forKey: "ForkMacUpdates.lastCheck") }
    }
}

private enum ForkUpdatesCredential {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "\(Bundle.main.bundleIdentifier ?? "org.fork.Telegram").github-updates",
         kSecAttrAccount as String: "releases"]
    }
    static func read() -> String? {
        var query = self.query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    static func save(_ token: String) -> Bool {
        guard !token.isEmpty, token.utf8.count <= 512,
              token.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95 }),
              let data = token.data(using: .utf8) else { return false }
        let attrs: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        return status == errSecItemNotFound ? SecItemAdd(query.merging(attrs) { _, new in new } as CFDictionary, nil) == errSecSuccess : status == errSecSuccess
    }
    static func remove() -> Bool {
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

private func forkReleaseURL(_ release: DocumentForkRelease) -> URL? {
    URL(string: "https://github.com/vientooscuro/telegram-macos/releases/tag/" + release.tag)
}

public enum ForkUpdatesAutomatic {
    private static var checking = false
    private static var timer: Foundation.Timer?
    public static func start() {
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in check() }
        timer = Foundation.Timer.scheduledTimer(withTimeInterval: 900, repeats: true) { _ in check() }
        check()
    }
    private static func check() {
        let preferences = ForkUpdatesPreferences()
        let now = Date().timeIntervalSince1970
        guard ForkUpdatesPolicy.shouldStart(now: now, lastCheck: preferences.lastCheck, lastAttempt: preferences.lastAttempt, enabled: preferences.automatically, inFlight: checking),
              let text = Bundle.main.infoDictionary?["CFBundleVersion"] as? String, let build = Int(text) else { return }
        checking = true
        preferences.lastAttempt = now
        let revision = preferences.revision
        let prereleases = preferences.prereleases
        _ = DocumentForkReleaseClient().check(currentBuild: build, includePrereleases: prereleases, token: ForkUpdatesCredential.read()) { result in
            checking = false
            guard ForkUpdatesPolicy.acceptsResponse(requestRevision: revision, currentRevision: preferences.revision, requestedPrereleases: prereleases, currentPrereleases: preferences.prereleases, enabled: preferences.automatically) else { return }
            switch result {
            case .noReleases, .unrecognized, .upToDate, .available: preferences.lastCheck = now
            case .inaccessible, .failed: break
            }
            guard case let .available(release) = result, let url = forkReleaseURL(release) else { return }
            let alert = NSAlert()
            alert.messageText = release.title
            alert.informativeText = release.notes
            alert.addButton(withTitle: "Open")
            alert.addButton(withTitle: "Later")
            if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(url) }
        }
    }
}

enum ForkUpdatesLoomLibrary {
    static func make() -> LoomLibraries {
        let libraries = LoomLibraries([LoomTelegramLibraries.forkUpdates])
        let prefs = ForkUpdatesPreferences()
        let promise = ValuePromise(Value.record([:]), ignoreRepeated: true)
        var status = ""
        var checking = false
        var release: DocumentForkRelease?
        var configured = ForkUpdatesCredential.read() != nil
        func publish() {
            promise.set(.record(["automatic": .bool(prefs.automatically), "prereleases": .bool(prefs.prereleases),
                "configured": .bool(configured), "status": .string(status), "title": .string(release?.title ?? ""), "notes": .string(release?.notes ?? "")]))
        }
        publish()
        libraries.implementSource("forkUpdates.state") { _, _, update in
            let disposable = promise.get().start(next: update)
            return { disposable.dispose() }
        }
        libraries.implementAction("forkUpdates.toggle") { args, _ in
            switch args.first?.text {
            case "automatic": prefs.automatically = !prefs.automatically
            case "prereleases": prefs.prereleases = !prefs.prereleases
            default: return
            }
            prefs.revision = prefs.revision &+ 1
            publish()
        }
        libraries.implementAction("forkUpdates.check") { _, _ in
            guard !checking, let text = Bundle.main.infoDictionary?["CFBundleVersion"] as? String, let build = Int(text) else { return }
            checking = true
            status = "checking"
            release = nil
            publish()
            _ = DocumentForkReleaseClient().check(currentBuild: build, includePrereleases: prefs.prereleases, token: ForkUpdatesCredential.read()) { result in
                checking = false
                switch result {
                case .noReleases: status = "noReleases"
                case .unrecognized: status = "unrecognized"
                case .upToDate: status = "upToDate"
                case .inaccessible: status = "inaccessible"
                case .failed: status = "failed"
                case let .available(value): status = "available"; release = value
                }
                publish()
            }
        }
        libraries.implementAction("forkUpdates.openRelease") { _, _ in
            if let release, let url = forkReleaseURL(release) { NSWorkspace.shared.open(url) }
        }
        libraries.implementAction("forkUpdates.saveToken") { args, call in
            guard let event = args.first?.text, let view = call.origin as? LoomView else { return }
            let input = view.secretField("forkUpdates.token")
            let ok = ForkUpdatesCredential.save(input.text.trimmingCharacters(in: .whitespacesAndNewlines))
            input.clear()
            if ok { configured = true; prefs.lastCheck = 0; prefs.lastAttempt = 0; prefs.revision = prefs.revision &+ 1 }
            status = ok ? "saved" : "tokenError"
            publish()
            call.send(event, [.string(status)])
        }
        libraries.implementAction("forkUpdates.removeToken") { args, call in
            guard let event = args.first?.text else { return }
            let ok = ForkUpdatesCredential.remove()
            if ok { configured = false; prefs.lastCheck = 0; prefs.lastAttempt = 0; prefs.revision = prefs.revision &+ 1 }
            status = ok ? "removed" : "tokenError"
            publish()
            call.send(event, [.string(status)])
        }
        return libraries
    }
}
