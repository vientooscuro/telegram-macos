import DocumentXPC
import InAppSettings
import LoomCore
import LoomTelegram
import LoomUI
import TelegramContext

enum RelayArchiveSettingsLoomLibrary {
    static func make(context: any AccountContextProtocol) -> LoomLibraries {
        let libraries = LoomLibraries([LoomTelegramLibraries.relayArchiveSettings])
        let recordID = context.account.id.int64
        let userID = context.peerId.id._internalGetInt64Value()

        libraries.implementSource("relayArchiveSettings.state") { _, _, update in
            update(.record([
                "configured": .bool((try? RelayArchiveKeychain.containsConfiguration(recordID: recordID, userID: userID)) == true)
            ]))
            return {}
        }

        libraries.implementAsync("relayArchiveSettings.save") { _, call in
            guard context.isCurrent, let view = call.origin as? LoomView else {
                call.reply(.string("unavailable"))
                return
            }
            let originText = view.secretField("relayArchive.origin").text
            let token = view.secretField("relayArchive.token").text
            guard let origin = RelayArchiveKeychain.canonicalOrigin(originText) else {
                call.reply(.string("invalidOrigin"))
                return
            }

            let request = DeletedArchiveRelayClient(origin: origin).fetchPage(
                token: token, accountId: userID, peer: .user(userID), limit: 1, offset: 0
            ) { response in
                guard !call.isCancelled, let view = call.origin as? LoomView else { return }
                guard context.isCurrent else {
                    call.reply(.string("unavailable"))
                    return
                }
                let originField = view.secretField("relayArchive.origin")
                let tokenField = view.secretField("relayArchive.token")
                guard originField.text == originText, tokenField.text == token else {
                    call.reply(.string("changed"))
                    return
                }
                switch response {
                case .success:
                    do {
                        try RelayArchiveKeychain.save(recordID: recordID, userID: userID, originText: originText, token: token)
                        originField.clear()
                        tokenField.clear()
                        call.reply(.string("saved"))
                    } catch {
                        call.reply(.string("keychainError"))
                    }
                case .failure(.invalidConfiguration):
                    call.reply(.string("invalidToken"))
                case .failure(.unauthorized):
                    call.reply(.string("unauthorized"))
                case .failure(.serverStatus(409)):
                    call.reply(.string("notObserved"))
                case .failure:
                    call.reply(.string("unavailable"))
                }
            }
            call.onCancel { request.cancel() }
        }

        libraries.implementAction("relayArchiveSettings.remove") { args, call in
            guard let event = args.first?.text else { return }
            do {
                try RelayArchiveKeychain.remove(recordID: recordID, userID: userID)
                call.send(event, [.string("removed")])
            } catch {
                call.send(event, [.string("keychainError")])
            }
        }
        return libraries
    }
}
