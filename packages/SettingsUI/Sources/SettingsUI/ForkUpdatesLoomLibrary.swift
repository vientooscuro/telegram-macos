import InputDataUI
import PlatformServices
import DocumentXPC
import Foundation
import LoomCore
import LoomTelegram
import LoomUI
import SwiftSignalKit

private struct ForkUpdatesPreferences {
    private let defaults = UserDefaults.settings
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
    private static var service: String { "\(Bundle.main.bundleIdentifier ?? "org.fork.Telegram").github-updates" }
    static func read() -> String? {
        guard let data = try? Platform.current.secrets.read(service: service, account: "releases") else { return nil }
        return String(data: data, encoding: .utf8)
    }
    static func save(_ token: String) -> Bool {
        guard !token.isEmpty, token.utf8.count <= 512,
              token.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95 }),
              let data = token.data(using: .utf8) else { return false }
        return (try? Platform.current.secrets.save(data, service: service, account: "releases")) != nil
    }
    static func remove() -> Bool {
        (try? Platform.current.secrets.remove(service: service, account: "releases")) != nil
    }
}

private func forkReleaseURL(_ release: DocumentForkRelease) -> URL? {
    URL(string: "https://github.com/vientooscuro/telegram-macos/releases/tag/" + release.tag)
}

public enum ForkUpdatesAutomatic {
    private static var checking = false
    private static var timer: Foundation.Timer?
    public static func start() {
        NotificationCenter.default.addObserver(forName: Platform.current.application.notification(.didBecomeActive), object: nil, queue: .main) { _ in check() }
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
            case .noReleases, .unrecognized, .upToDate: preferences.lastCheck = now
            case .available, .inaccessible, .failed: break
            }
            guard case let .available(release) = result, let url = forkReleaseURL(release) else { return }
            guard let window = Platform.current.application.keyWindow as? PlatformWindow else { return }
            preferences.lastCheck = now
            LoomAppUI.confirmed(release.notes, title: release.title, ok: "Open", for: window).startStandalone(next: { accepted in
                if accepted { Platform.current.workspace.open(url) }
            })
        }
    }
}

final class ForkUpdatesLoomLibrary: LoomBoundLibrary {
    private let libraries: LoomLibraries
    init?(_ arguments: LoomScreenArguments) {
        libraries = Self.make()
    }
    func bind(_ screen: inout LoomScreenConfiguration) { screen.libraries = screen.libraries?.merged(with: libraries) ?? libraries }

    static func make() -> LoomLibraries {
        let libraries = LoomLibraries([LoomTelegramLibraries.library("forkUpdates")])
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
            if let release, let url = forkReleaseURL(release) { Platform.current.workspace.open(url) }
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
