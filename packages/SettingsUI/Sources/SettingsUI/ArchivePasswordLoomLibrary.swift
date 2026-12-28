import InputDataUI
import Foundation
import InAppSettings
import LoomCore
import LoomTelegram
import LoomUI
import SwiftSignalKit
import TelegramContext

final class ArchivePasswordLoomLibrary: LoomBoundLibrary {
    private let libraries: LoomLibraries
    init?(_ arguments: LoomScreenArguments) {
        guard let context = arguments.context else { return nil }
        guard let mode: ArchiveLockPasswordMode = arguments.native("mode") else { return nil }
        libraries = Self.make(context: context, mode: mode)
    }
    func bind(_ screen: inout LoomScreenConfiguration) { screen.libraries = screen.libraries?.merged(with: libraries) ?? libraries }

    static func make(context: any AccountContextProtocol, mode: ArchiveLockPasswordMode) -> LoomLibraries {
        let libraries = LoomLibraries([LoomTelegramLibraries.library("archive")])
        let operation = Operation()
        libraries.implementAction("archive.submitPassword") { args, call in
            guard let event = args.first?.text, let view = call.origin as? LoomView else { return }
            guard let session = AppActions.perform(.archiveLockSession, context), !operation.running,
                  context.isCurrent, !context.isExternal, !context.isSupport else {
                call.send(event, [.string("unavailable")])
                return
            }

            let currentField = view.secretField("archiveLock.current")
            let replacementField = view.secretField("archiveLock.new")
            let confirmationField = view.secretField("archiveLock.confirm")
            let password = currentField.text
            let replacement = replacementField.text
            let confirmation = confirmationField.text
            currentField.clear()
            replacementField.clear()
            confirmationField.clear()

            let accountId = context.account.id
            let snapshot = session.state
            let expected = snapshot.credential(accountId)
            guard snapshot.status(accountId) != .unavailable, (mode == .set) == (expected == nil) else {
                call.send(event, [.string("unavailable")])
                return
            }
            if mode == .enableBiometrics, AppActions.perform(.archiveLockBiometricsAvailable, context) != true {
                call.send(event, [.string("unavailable")])
                return
            }
            if mode == .set || mode == .change {
                guard replacement == confirmation, replacement.count >= ArchiveLockCredential.minimumLength,
                      replacement.utf8.count <= ArchiveLockCredential.maximumBytes else {
                    call.send(event, [.string("mismatch")])
                    return
                }
            }

            operation.running = true
            DispatchQueue.global(qos: .userInitiated).async { [weak operation] in
                let verified = expected?.verifies(password: password) ?? (mode == .set)
                let newCredential: ArchiveLockCredential? = if !verified {
                    nil
                } else {
                    switch mode {
                    case .set, .change:
                        ArchiveLockCredential.make(password: replacement, authorizationID: expected?.authorizationID)?.withBiometrics(expected?.usesBiometrics == true)
                    case .enableBiometrics, .disableBiometrics:
                        expected?.withBiometrics(mode == .enableBiometrics)
                    case .unlock, .remove:
                        nil
                    }
                }
                DispatchQueue.main.async { [weak operation] in
                    guard let operation else { return }
                    guard context.isCurrent, session.state.generation == snapshot.generation else {
                        operation.running = false
                        call.send(event, [.string("unavailable")])
                        return
                    }
                    guard verified else {
                        operation.running = false
                        call.send(event, [.string("invalid")])
                        return
                    }
                    if mode == .unlock, let expected {
                        let authorized = session.authorize(accountId: accountId, credential: expected, generation: snapshot.generation)
                        if authorized {
                            AppActions.perform(.archiveLockDidUnlock, context, HiddenAccountOwner(accountId: accountId.int64, authorizationID: expected.authorizationID))
                        }
                        operation.running = false
                        call.send(event, [.string(authorized ? "success" : "unavailable")])
                        return
                    }
                    guard mode == .remove || newCredential != nil else {
                        operation.running = false
                        call.send(event, [.string("unavailable")])
                        return
                    }
                    let permit = operation.permit
                    operation.disposable.set((ArchiveLockStore.replace(accountManager: context.sharedContext.accountManager,
                        accountId: accountId, expected: expected, replacement: newCredential, isAllowed: {
                            permit.with { $0 } && session.state.generation == snapshot.generation
                        }) |> deliverOnMainQueue).start(next: { [weak operation] changed in
                            operation?.running = false
                            call.send(event, [.string(changed ? "success" : "unavailable")])
                        }))
                }
            }
        }
        return libraries
    }

    private final class Operation {
        let permit = Atomic(value: true)
        let disposable = MetaDisposable()
        var running = false

        deinit {
            _ = permit.swap(false)
            disposable.dispose()
        }
    }
}
