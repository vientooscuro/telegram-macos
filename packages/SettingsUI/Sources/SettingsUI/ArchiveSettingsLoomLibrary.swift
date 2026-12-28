import InputDataUI
import Foundation
import SwiftSignalKit
import TelegramCore
import TelegramContext
import LoomCore
import LoomTelegram
import InAppSettings

final class ArchiveSettingsLoomLibrary: LoomBoundLibrary {
    private let libraries: LoomLibraries
    init?(_ arguments: LoomScreenArguments) {
        guard let context = arguments.context else { return nil }
        libraries = Self.make(context: context)
    }
    func bind(_ screen: inout LoomScreenConfiguration) { screen.libraries = screen.libraries?.merged(with: libraries) ?? libraries }

    static func make(context: any AccountContextProtocol) -> LoomLibraries {
        let libraries = LoomLibraries([LoomTelegramLibraries.library("archive")])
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
