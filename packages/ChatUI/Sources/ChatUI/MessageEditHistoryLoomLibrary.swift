import DocumentXPC
import Foundation
import HiddenChats
import InAppSettings
import InputDataUI
import LoomCore
import LoomTelegram
import Postbox
import SwiftSignalKit
import TelegramContext
import TelegramCore

final class MessageEditHistoryLoomLibrary: LoomBoundLibrary {
    static func canOpen(_ message: Message, context: any AccountContextProtocol) -> Bool {
        FastSettings.saveMessageEditHistory && canRead(context, peerId: message.id.peerId)
            && (message.attributes.contains { $0 is EditedMessageAttribute }
                || LocalEditHistoryJournal.shared.hasEdits(account: context.peerId.toInt64(), peer: message.id.peerId.toInt64(),
                                                         namespace: message.id.namespace, message: message.id.id))
    }

    static func open(context: any AccountContextProtocol, messageId: MessageId) {
        LoomScreens.open("chat.message.edit-history", context: context, native: ["messageId": messageId], presentation: .modal)
    }

    private let session: Session

    init?(_ arguments: LoomScreenArguments) {
        guard let context = arguments.context, let messageId: MessageId = arguments.native("messageId") else { return nil }
        session = Session(context: context, messageId: messageId)
    }

    func bind(_ screen: inout LoomScreenConfiguration) {
        let session = self.session
        let libraries = LoomLibraries([LoomTelegramLibraries.messageEditHistory])
        libraries.bindSource("messageEditHistory.state") { session.observe($0.update) }
        libraries.bindAction("messageEditHistory.load") { _ in session.load() }
        libraries.bindAction("messageEditHistory.removeLocal") { (id: String, _: LoomCall) in session.removeLocal(id: id) }
        screen.libraries = libraries
    }

    private static func canRead(_ context: any AccountContextProtocol, peerId: PeerId) -> Bool {
        context.isCurrent && !context.isFrozen && !context.isExternal && !context.isSupport
            && !context.sharedContext.lockState.isLocked
            && HiddenChatsContext.context(for: context.account).currentIfLoaded?.isVisible(peerId) == true
    }

    private final class Session {
        private let context: any AccountContextProtocol
        private let messageId: MessageId
        private let state = ValuePromise<Value>(.record([
            "local": .list([]), "relay": .list([]), "status": .string("blocked"), "more": .bool(false)
        ]), ignoreRepeated: true)
        private let dates = DateFormatter()
        private var hasAccess = false
        private var status = "blocked"
        private var relayPeer: DocumentRelayArchivePeer?
        private var request: DocumentCancellation?
        private var local: [MessageSavingRecord] = []
        private var relay: [DocumentRelayEditVersion] = []
        private var nextVersion: Int64? = 0

        init(context: any AccountContextProtocol, messageId: MessageId) {
            self.context = context
            self.messageId = messageId
            dates.dateStyle = .medium
            dates.timeStyle = .short
        }

        func observe(_ update: @escaping (Value) -> Void) -> () -> Void {
            let stateDisposable = state.get().start(next: update)
            let accessDisposable = (combineLatest(
                HiddenChatsContext.context(for: context.account).visibility,
                context.sharedContext.lockStates |> map(\.isLocked) |> distinctUntilChanged,
                context.sharedContext.activeAccounts |> map { $0.primary?.id } |> distinctUntilChanged,
                context.account.postbox.peerView(id: messageId.peerId),
                FastSettings.saveMessageEditHistoryChanged
            ) |> deliverOnMainQueue).start(next: { [weak self] visibility, locked, activeAccount, view, enabled in
                guard let self else { return }
                let peerId = self.messageId.peerId
                guard enabled, !locked, activeAccount == self.context.account.id, visibility.isVisible(peerId),
                      MessageEditHistoryLoomLibrary.canRead(self.context, peerId: peerId) else {
                    self.clear()
                    return
                }
                let justOpened = !self.hasAccess
                self.hasAccess = true
                if justOpened {
                    self.refreshLocal()
                }
                let relayPeer: DocumentRelayArchivePeer?
                if self.messageId.namespace == Namespaces.Message.Cloud, let peer = view.peers[peerId] {
                    relayPeer = DeletedArchiveLoomLibrary.archivePeer(peer: peer, cachedData: view.cachedData,
                                                                     accountPeerId: self.context.peerId,
                                                                     contentSettings: self.context.contentSettings)
                } else {
                    relayPeer = nil
                }
                guard justOpened || relayPeer != self.relayPeer else { return }
                self.request?.cancel()
                self.request = nil
                self.relay.removeAll()
                self.nextVersion = 0
                self.relayPeer = relayPeer
                if relayPeer != nil {
                    self.load()
                } else {
                    self.publish("loaded")
                }
            })
            let journalDisposable = (LocalEditHistoryJournal.shared.changes |> deliverOnMainQueue).start(next: { [weak self] _ in
                guard let self, self.hasAccess, FastSettings.saveMessageEditHistory,
                      MessageEditHistoryLoomLibrary.canRead(self.context, peerId: self.messageId.peerId) else { return }
                if self.refreshLocal() { self.publish(self.status) }
            })
            return { [weak self] in
                stateDisposable.dispose()
                accessDisposable.dispose()
                journalDisposable.dispose()
                self?.clear()
            }
        }

        func removeLocal(id: String) {
            guard hasAccess, FastSettings.saveMessageEditHistory,
                  MessageEditHistoryLoomLibrary.canRead(context, peerId: messageId.peerId) else { return }
            LocalEditHistoryJournal.shared.remove(id: id, account: context.peerId.toInt64(), peer: messageId.peerId.toInt64(),
                                                  namespace: messageId.namespace, message: messageId.id)
        }

        @discardableResult
        private func refreshLocal() -> Bool {
            let updated = LocalEditHistoryJournal.shared.edits(account: context.peerId.toInt64(), peer: messageId.peerId.toInt64(),
                                                               namespace: messageId.namespace, message: messageId.id)
            guard local != updated else { return false }
            local = updated
            return true
        }

        func load() {
            guard hasAccess, FastSettings.saveMessageEditHistory,
                  MessageEditHistoryLoomLibrary.canRead(context, peerId: messageId.peerId) else { clear(); return }
            guard request == nil, let relayPeer, let afterVersion = nextVersion else { return }
            let accountId = context.peerId.id._internalGetInt64Value()
            guard let settings = try? RelayArchiveKeychain.configuration(recordID: context.account.id.int64, userID: accountId) else {
                nextVersion = nil
                publish("unavailable")
                return
            }

            publish("loading")
            request = EditHistoryRelayClient(origin: settings.origin).fetchPage(
                token: settings.token, accountId: accountId, peer: relayPeer, messageId: messageId.id, afterVersion: afterVersion
            ) { [weak self] result in
                guard let self else { return }
                self.request = nil
                guard self.hasAccess, FastSettings.saveMessageEditHistory,
                      MessageEditHistoryLoomLibrary.canRead(self.context, peerId: self.messageId.peerId) else { self.clear(); return }
                switch result {
                case let .success(page):
                    self.relay.append(contentsOf: page.versions)
                    self.nextVersion = page.hasMore ? page.nextVersion : nil
                    self.publish("loaded")
                case .failure:
                    self.publish("unavailable")
                }
            }
        }

        private func clear() {
            request?.cancel()
            request = nil
            hasAccess = false
            relayPeer = nil
            nextVersion = 0
            local.removeAll()
            relay.removeAll()
            publish("blocked")
        }

        private func publish(_ status: String) {
            self.status = status
            let localRows = local.map { row in
                let date = dates.string(from: Date(timeIntervalSince1970: Double(row.savedAt)))
                let header = row.authorName.isEmpty ? date : "\(row.authorName) · \(date)"
                return Value.record(["id": .string(row.id), "text": .string(row.text), "header": .string(header)])
            }
            let relayRows = relay.map { row in
                Value.record(["id": .string(String(row.version)), "text": .string(row.text),
                              "date": .string(row.editDate.map(dates.string(from:)) ?? "")])
            }
            state.set(.record(["local": .list(localRows), "relay": .list(relayRows), "status": .string(status),
                               "more": .bool(relayPeer != nil && nextVersion != nil && status != "loading")]))
        }
    }
}
