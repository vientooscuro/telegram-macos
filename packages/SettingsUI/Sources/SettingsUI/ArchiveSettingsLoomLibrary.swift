import Foundation
import SwiftSignalKit
import TelegramCore
import TelegramContext
import LoomCore
import LoomTelegram
import InAppSettings

enum ArchiveSettingsLoomLibrary {
    static func make(context: any AccountContextProtocol, privacy: GlobalPrivacySettings?, update: @escaping (GlobalPrivacySettings) -> Void) -> LoomLibraries {
        let libraries = LoomLibraries(LoomTelegramLibraries.declarations)
        let store = ArchiveSettingsStore(context: context, privacy: privacy, update: update)
        libraries.implementSource("archive.settings") { _, _, update in
            store.subscribe(update)
        }
        libraries.implementAction("archive.set") { args, _ in
            guard args.count == 2 else { return }
            store.set(args[0].text, args[1].isTruthy)
        }
        libraries.implementSource("archive.lockStatus") { _, _, update in
            guard let session = AppActions.perform(.archiveLockSession, context) else {
                update(.string("unavailable"))
                return {}
            }
            let disposable = (session.changes |> map { $0.status(context.account.id) } |> distinctUntilChanged |> deliverOnMainQueue).start(next: { status in
                switch status {
                case .unavailable: update(.string("unavailable"))
                case .disabled: update(.string("disabled"))
                case .locked: update(.string("locked"))
                case .unlocked: update(.string("unlocked"))
                }
            })
            return { disposable.dispose() }
        }
        libraries.implementAction("archive.lockAction") { args, _ in
            guard let action = args.first?.text else { return }
            if action == "lock" {
                AppActions.perform(.archiveLockNow, context)
            } else if let mode = ArchiveLockPasswordMode(rawValue: action) {
                AppActions.perform(.archiveLockShowPassword, context, mode)
            }
        }
        libraries.implementSource("archive.biometrics") { _, _, update in
            guard let session = AppActions.perform(.archiveLockSession, context), AppActions.perform(.archiveLockBiometricsAvailable, context) == true else {
                update(.record(["available": .bool(false), "enabled": .bool(false)]))
                return {}
            }
            let disposable = (session.changes |> deliverOnMainQueue).start(next: { state in
                update(.record(["available": .bool(true), "enabled": .bool(state.credential(context.account.id)?.usesBiometrics == true)]))
            })
            return { disposable.dispose() }
        }
        libraries.implementSource("archive.hiddenAccounts") { _, _, update in
            let rows = AppActions.perform(.archiveLockHiddenAccounts, context) ?? .single([])
            let disposable = (rows |> deliverOnMainQueue).start(next: { rows in
                update(.list(rows.map { .record(["id": .string(String($0.id)), "title": .string($0.title), "hidden": .bool($0.hidden)]) }))
            })
            return { disposable.dispose() }
        }
        libraries.implementAction("archive.setAccountHidden") { args, _ in
            guard args.count == 2, let id = Int64(args[0].text) else { return }
            AppActions.perform(.archiveLockSetAccountHidden, context, (id, args[1].isTruthy))
        }
        return libraries
    }
}

private final class ArchiveSettingsStore {
    private let context: any AccountContextProtocol
    private let disposable = MetaDisposable()
    private let update: (GlobalPrivacySettings) -> Void
    private var current: GlobalPrivacySettings
    private var hasPrivacy: Bool
    private var editsBeforeFetch: [WritableKeyPath<GlobalPrivacySettings, Bool>: Bool]? = [:]
    private var subscribers: [Int: (Value) -> Void] = [:]
    private var nextId = 0

    init(context: any AccountContextProtocol, privacy: GlobalPrivacySettings?, update: @escaping (GlobalPrivacySettings) -> Void) {
        self.context = context
        self.update = update
        self.current = privacy ?? .init(
            automaticallyArchiveAndMuteNonContacts: false,
            keepArchivedUnmuted: false,
            keepArchivedFolders: false,
            hideReadTime: false,
            nonContactChatsPrivacy: .everybody,
            disallowedGifts: [],
            displayGiftButton: false
        )
        self.hasPrivacy = privacy != nil
        disposable.set((context.engine.privacy.requestAccountPrivacySettings() |> deliverOnMainQueue).start(next: { [weak self] privacy in
            self?.applyFetched(privacy.globalSettings)
        }))
    }

    deinit {
        disposable.dispose()
    }

    private func value(_ settings: GlobalPrivacySettings) -> Value {
        .record(["unmuted": .bool(settings.keepArchivedUnmuted), "folders": .bool(settings.keepArchivedFolders), "newChats": .bool(settings.automaticallyArchiveAndMuteNonContacts)])
    }

    private func applyFetched(_ settings: GlobalPrivacySettings) {
        var merged = settings
        for (key, on) in editsBeforeFetch ?? [:] {
            merged[keyPath: key] = on
        }
        editsBeforeFetch = nil
        hasPrivacy = true
        publish(merged, persist: merged != settings)
    }

    private func publish(_ settings: GlobalPrivacySettings, persist: Bool) {
        current = settings
        if persist {
            _ = context.engine.privacy.updateGlobalPrivacySettings(settings: settings).start()
        }
        let v = value(current)
        subscribers.values.forEach { $0(v) }
        if hasPrivacy { update(current) }
    }

    func subscribe(_ update: @escaping (Value) -> Void) -> () -> Void {
        let id = nextId
        nextId += 1
        subscribers[id] = update
        update(value(current))
        return { [weak self] in self?.subscribers[id] = nil }
    }

    func set(_ key: String, _ on: Bool) {
        let field: WritableKeyPath<GlobalPrivacySettings, Bool>
        switch key {
        case "unmuted": field = \.keepArchivedUnmuted
        case "folders": field = \.keepArchivedFolders
        case "newChats": field = \.automaticallyArchiveAndMuteNonContacts
        default: return
        }
        editsBeforeFetch?[field] = on
        var settings = current
        settings[keyPath: field] = on
        publish(settings, persist: hasPrivacy)
    }
}
