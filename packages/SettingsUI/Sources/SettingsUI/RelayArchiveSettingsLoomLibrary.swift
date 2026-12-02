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

        libraries.implementAction("relayArchiveSettings.save") { args, call in
            guard let event = args.first?.text, let view = call.origin as? LoomView else { return }
            let origin = view.secretField("relayArchive.origin")
            let token = view.secretField("relayArchive.token")
            let result: String
            do {
                try RelayArchiveKeychain.save(recordID: recordID, userID: userID, originText: origin.text, token: token.text)
                origin.clear()
                token.clear()
                result = "saved"
            } catch RelayArchiveKeychain.Failure.invalidOrigin {
                result = "invalidOrigin"
            } catch RelayArchiveKeychain.Failure.invalidToken {
                result = "invalidToken"
            } catch {
                result = "keychainError"
            }
            call.send(event, [.string(result)])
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
