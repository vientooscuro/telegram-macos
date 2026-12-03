import DocumentXPC
import Foundation
import InAppSettings
import LoomCore
import LoomTelegram
import LoomUI
import Security
import SwiftSignalKit
import TelegramContext
import TelegramCore

enum RelayArchiveSettingsLoomLibrary {
    private static func provisioningCredential() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "dev.gelfand.telegram-relay.provisioning",
            kSecAttrAccount as String: "push.gelfand.dev",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, !data.isEmpty, data.count <= 512 else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func make(context: any AccountContextProtocol) -> LoomLibraries {
        let libraries = LoomLibraries([LoomTelegramLibraries.relayArchiveSettings])
        let recordID = context.account.id.int64
        let userID = context.peerId.id._internalGetInt64Value()
        let origin = DocumentRelayProvisioningClient.origin.absoluteString
        var pending: (client: DocumentRelayProvisioningClient, id: String)?
        var issuedToken: String?

        func save(_ token: String, call: LoomCall) {
            guard !call.isCancelled, context.isCurrent else {
                call.reply(.string("unavailable"))
                return
            }
            do {
                try RelayArchiveKeychain.save(recordID: recordID, userID: userID, originText: origin, token: token)
                issuedToken = nil
                call.reply(.string("saved"))
            } catch {
                issuedToken = token
                call.reply(.string("keychainError"))
            }
        }

        func finish(_ result: Result<DocumentRelayProvisioningReply, DocumentRelayArchiveFailure>, call: LoomCall) {
            guard !call.isCancelled, context.isCurrent else {
                call.reply(.string("unavailable"))
                return
            }
            switch result {
            case let .success(.grant(accountID, token)) where accountID == userID:
                save(token, call: call)
            case .failure(.unauthorized):
                call.reply(.string("rejected"))
            default:
                call.reply(.string("unavailable"))
            }
        }

        libraries.implementSource("relayArchiveSettings.state") { _, _, update in
            update(.record([
                "configured": .bool((try? RelayArchiveKeychain.containsConfiguration(recordID: recordID, userID: userID)) == true)
            ]))
            return {}
        }

        libraries.implementAsync("relayArchiveSettings.connect") { _, call in
            guard context.isCurrent, !context.isExternal, !context.isSupport else {
                call.reply(.string("unavailable"))
                return
            }
            if let issuedToken {
                save(issuedToken, call: call)
                return
            }
            guard let credential = provisioningCredential() else {
                call.reply(.string("missingCredential"))
                return
            }
            do {
                _ = try RelayArchiveKeychain.containsConfiguration(recordID: recordID, userID: userID)
            } catch {
                call.reply(.string("keychainError"))
                return
            }

            let client = DocumentRelayProvisioningClient(credential: credential)
            let operation = DisposableSet()
            call.onCancel { operation.dispose() }
            let request = client.request(.begin) { result in
                guard !call.isCancelled, context.isCurrent else {
                    operation.dispose()
                    call.reply(.string("unavailable"))
                    return
                }
                guard case let .success(.challenge(id, token)) = result else {
                    operation.dispose()
                    if case .failure(.unauthorized) = result {
                        call.reply(.string("rejected"))
                    } else {
                        call.reply(.string("unavailable"))
                    }
                    return
                }
                let approval = approveAuthTransferToken(account: context.account, token: token, activeSessionsContext: context.activeSessionsContext)
                operation.add((approval |> deliverOnMainQueue).start(next: { _ in
                    guard !call.isCancelled, context.isCurrent else {
                        operation.dispose()
                        call.reply(.string("unavailable"))
                        return
                    }
                    let complete = client.request(.complete(id: id)) { result in
                        defer { operation.dispose() }
                        guard !call.isCancelled, context.isCurrent else {
                            call.reply(.string("unavailable"))
                            return
                        }
                        if case .failure(.serverStatus(428)) = result {
                            pending = (client, id)
                            call.reply(.string("passwordRequired"))
                        } else {
                            finish(result, call: call)
                        }
                    }
                    operation.add(ActionDisposable { complete.cancel() })
                }, error: { _ in
                    operation.dispose()
                    call.reply(.string("approvalFailed"))
                }))
            }
            operation.add(ActionDisposable { request.cancel() })
        }

        libraries.implementAsync("relayArchiveSettings.submitPassword") { _, call in
            guard context.isCurrent, !context.isExternal, !context.isSupport,
                  let login = pending, let view = call.origin as? LoomView else {
                call.reply(.string("unavailable"))
                return
            }
            let field = view.secretField("relayArchive.password")
            let password = field.text
            guard !password.isEmpty else {
                call.reply(.string("passwordEmpty"))
                return
            }
            field.clear()
            pending = nil
            let request = login.client.request(.password(id: login.id, password: password)) { result in
                finish(result, call: call)
            }
            call.onCancel { request.cancel() }
        }

        libraries.implementAction("relayArchiveSettings.remove") { args, call in
            guard let event = args.first?.text, context.isCurrent else { return }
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
