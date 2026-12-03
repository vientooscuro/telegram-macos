import DocumentXPC
import Foundation
import HiddenChats
import InAppSettings
import LoomCore
import LoomTelegram
import Postbox
import SwiftSignalKit
import TelegramContext
import TelegramCore
import TelegramUtils

enum DeletedArchiveLoomLibrary {
    struct Pagination {
        private(set) var messages: [DocumentRelayArchiveMessage] = []
        private(set) var nextOffset: Int? = 0
        private(set) var hasLoaded = false
        private var seen = Set<Int32>()

        var hasMore: Bool {
            return hasLoaded && nextOffset != nil
        }

        mutating func append(_ page: DocumentRelayArchivePage) {
            for message in page.messages where seen.insert(message.messageId).inserted {
                messages.append(message)
            }
            hasLoaded = true
            nextOffset = page.hasMore ? page.nextOffset : nil
        }

        mutating func reset() {
            self = Pagination()
        }
    }

    static func isAvailable(context: any AccountContextProtocol, peer: Peer, cachedData: CachedPeerData?) -> Bool {
        return canUseArchive(context: context, peerId: peer.id)
            && peer.restrictionText(context.contentSettings) == nil
    }

    static func make(context: any AccountContextProtocol, peerId: PeerId) -> LoomLibraries {
        let session = Session(context: context, peerId: peerId)
        let libraries = LoomLibraries([LoomTelegramLibraries.deletedArchive])
        libraries.implementSource("deletedArchive.state") { _, _, update in
            session.observe(update)
        }
        libraries.implementAction("deletedArchive.load") { _, _ in
            session.load()
        }
        libraries.implementAction("deletedArchive.cancel") { _, _ in
            session.cancel()
        }
        return libraries
    }

    private static func canUseArchive(context: any AccountContextProtocol, peerId: PeerId) -> Bool {
        guard FastSettings.showDeletedMessages, context.isCurrent, !context.isFrozen, !context.isExternal, !context.isSupport,
              ChatUIHooks.shared.appIsLockedValue() == false,
              let visibility = HiddenChatsContext.context(for: context.account).currentIfLoaded else {
            return false
        }
        return visibility.isVisible(peerId)
    }

    static func archivePeer(peer: Peer, cachedData: CachedPeerData?, accountPeerId: PeerId, contentSettings: ContentSettings) -> DocumentRelayArchivePeer? {
        guard peer.restrictionText(contentSettings) == nil else { return nil }
        let id = peer.id.id._internalGetInt64Value()
        guard id > 0 else { return nil }
        switch (peer, cachedData) {
        case let (user as TelegramUser, _):
            guard user.id.namespace == Namespaces.Peer.CloudUser, !user.isDeleted else { return nil }
            return .user(id)
        case let (group as TelegramGroup, _):
            guard group.id.namespace == Namespaces.Peer.CloudGroup,
                  group.membership == .Member, group.migrationReference == nil,
                  !group.flags.contains(.deactivated) else { return nil }
            return .group(id)
        case let (channel as TelegramChannel, _):
            guard channel.id.namespace == Namespaces.Peer.CloudChannel,
                  channel.participationStatus == .member,
                  (cachedData as? CachedChannelData)?.isNotAccessible != true else { return nil }
            return .channel(id)
        default:
            return nil
        }
    }

    private final class Session {
        private let context: any AccountContextProtocol
        private let peerId: PeerId
        private let state = ValuePromise<Value>(.record(["status": .string("blocked"), "rows": .list([]), "more": .bool(false), "remote": .bool(false)]), ignoreRepeated: true)
        private let historyImport = MetaDisposable()
        private let localHistoryImport = MetaDisposable()
        private let mediaQueue: DeletedArchiveRelayMediaQueue
        private var peer: DocumentRelayArchivePeer?
        private var available = false
        private var status = "blocked"
        private var localRecords: [MessageSavingRecord] = []
        private var request: DocumentCancellation?
        private var requestId: UUID?
        private var pagination = Pagination()

        init(context: any AccountContextProtocol, peerId: PeerId) {
            self.context = context
            self.peerId = peerId
            self.mediaQueue = DeletedArchiveRelayMediaQueue(account: context.account, peerId: peerId)
        }

        func observe(_ update: @escaping (Value) -> Void) -> () -> Void {
            let stateDisposable = state.get().start(next: update)
            let visibility = HiddenChatsContext.context(for: context.account).visibility
            let locked = ChatUIHooks.shared.appIsLocked() ?? .single(true)
            let activeAccount = context.sharedContext.activeAccounts
            |> map { $0.primary?.id }
            |> distinctUntilChanged
            let peerView = context.account.postbox.peerView(id: peerId)
            let access = combineLatest(visibility, locked, activeAccount, peerView, FastSettings.showDeletedMessagesChanged, LocalDeletedMessagesJournal.shared.changes)
            |> deliverOnMainQueue
            let accessDisposable = access.start(next: { [weak self] visibility, locked, activeAccount, view, enabled, _ in
                guard let self else { return }
                guard enabled, !locked, activeAccount == context.account.id, visibility.isVisible(peerId),
                      DeletedArchiveLoomLibrary.canUseArchive(context: context, peerId: peerId),
                      let peer = view.peers[peerId],
                      peer.restrictionText(context.contentSettings) == nil else {
                    clear()
                    return
                }
                let wasBlocked = !available
                available = true
                let relayPeer = DeletedArchiveLoomLibrary.archivePeer(peer: peer, cachedData: view.cachedData, accountPeerId: context.peerId, contentSettings: context.contentSettings)
                if self.peer != relayPeer { mediaQueue.cancel() }
                self.peer = relayPeer
                localRecords = LocalDeletedMessagesJournal.shared.records(account: context.peerId.toInt64(), peer: peerId.toInt64())
                restoreLocal()
                if wasBlocked {
                    publish(status: "idle")
                } else {
                    publish(status: status)
                }
            })
            return { [weak self] in
                accessDisposable.dispose()
                stateDisposable.dispose()
                self?.clear()
            }
        }

        private func restoreLocal() {
            let context = self.context
            let visibility = HiddenChatsContext.context(for: context.account)
            let peerId = self.peerId
            let signal = LocalDeletedArchiveHistoryImport.restore(localRecords, into: context.account,
                recordId: context.account.id, accountPeerId: context.peerId, peerId: peerId, isAllowed: {
                    guard FastSettings.showDeletedMessages, context.isCurrent, !context.isFrozen, !context.isExternal,
                          !context.isSupport, ChatUIHooks.shared.appIsLockedValue() == false,
                          let current = visibility.currentIfLoaded else { return false }
                    return current.isVisible(peerId)
                })
            localHistoryImport.set(signal.start())
        }

        func load() {
            guard requestId == nil, let peer else { return }
            guard DeletedArchiveLoomLibrary.canUseArchive(context: context, peerId: peerId) else {
                clear()
                return
            }
            guard let offset = pagination.nextOffset else { return }
            let accountPeerId = context.peerId
            let accountId = accountPeerId.id._internalGetInt64Value()
            let recordId = context.account.id
            let configuration: RelayArchiveConfiguration
            do {
                guard let stored = try RelayArchiveKeychain.configuration(recordID: recordId.int64, userID: accountId) else {
                    mediaQueue.cancel()
                    pagination.reset()
                    publish(status: "setup")
                    return
                }
                configuration = stored
            } catch {
                mediaQueue.cancel()
                pagination.reset()
                publish(status: "setup")
                return
            }

            let id = UUID()
            requestId = id
            publish(status: "loading")
            let client = DeletedArchiveRelayClient(origin: configuration.origin)
            request = client.fetchPage(token: configuration.token, accountId: accountId, peer: peer, limit: 50, offset: offset) { [weak self] result in
                guard let self, requestId == id, let request else { return }
                guard self.peer != nil, DeletedArchiveLoomLibrary.canUseArchive(context: context, peerId: peerId) else {
                    clear()
                    return
                }
                if case let .success(page) = result {
                    let current = try? RelayArchiveKeychain.configuration(recordID: recordId.int64, userID: accountId)
                    guard current?.origin == configuration.origin, current?.token == configuration.token else {
                        stopRequest()
                        mediaQueue.cancel()
                        pagination.reset()
                        publish(status: "setup")
                        return
                    }
                    restore(page, request: request, requestId: id, recordId: recordId, accountPeerId: accountPeerId,
                            client: client, configuration: configuration, relayPeer: peer)
                    return
                }

                stopRequest()
                switch result {
                case .success:
                    break
                case .failure(.unauthorized):
                    mediaQueue.cancel()
                    pagination.reset()
                    publish(status: "unauthorized")
                case .failure(.invalidConfiguration):
                    mediaQueue.cancel()
                    pagination.reset()
                    publish(status: "setup")
                case .failure(.serverStatus(409)):
                    mediaQueue.cancel()
                    pagination.reset()
                    publish(status: "failed")
                case .failure:
                    publish(status: "failed")
                }
            }
        }

        private func restore(_ page: DocumentRelayArchivePage, request: DocumentCancellation, requestId: UUID,
                             recordId: AccountRecordId, accountPeerId: PeerId, client: DeletedArchiveRelayClient,
                             configuration: RelayArchiveConfiguration, relayPeer: DocumentRelayArchivePeer) {
            let visibility = HiddenChatsContext.context(for: context.account)
            let peerId = self.peerId
            let importSignal = DeletedArchiveHistoryImport.restore(page, into: context.account, recordId: recordId, accountPeerId: accountPeerId,
                peerId: peerId, contentSettings: context.contentSettings, isAllowed: {
                    guard !request.isCancelled, FastSettings.showDeletedMessages, let current = visibility.currentIfLoaded else { return false }
                    return current.isVisible(peerId)
                })
            historyImport.set((importSignal |> deliverOnMainQueue).start(next: { [weak self] accepted in
                guard let self, self.requestId == requestId else { return }
                guard accepted, peer != nil, DeletedArchiveLoomLibrary.canUseArchive(context: context, peerId: peerId) else {
                    clear()
                    return
                }
                stopRequest()
                pagination.append(page)
                publish(status: "loaded")
                mediaQueue.enqueue(page, client: client, token: configuration.token, relayPeer: relayPeer,
                                   contentSettings: context.contentSettings, authorize: { [weak self] in
                    guard let self, self.peer == relayPeer, context.account.id == recordId, context.peerId == accountPeerId,
                          DeletedArchiveLoomLibrary.canUseArchive(context: context, peerId: peerId) else { return false }
                    let current = try? RelayArchiveKeychain.configuration(recordID: recordId.int64,
                        userID: accountPeerId.id._internalGetInt64Value())
                    return current?.origin == configuration.origin && current?.token == configuration.token
                }, isAllowed: { [context] in
                    return DeletedArchiveLoomLibrary.canUseArchive(context: context, peerId: peerId)
                })
            }))
        }

        func cancel() {
            mediaQueue.cancel()
            guard requestId != nil else { return }
            stopRequest()
            publish(status: pagination.hasLoaded ? "loaded" : "idle")
        }

        private func stopRequest() {
            requestId = nil
            request?.cancel()
            request = nil
            historyImport.set(nil)
        }

        private func clear() {
            peer = nil
            available = false
            localRecords = []
            localHistoryImport.set(nil)
            mediaQueue.cancel()
            stopRequest()
            pagination.reset()
            publish(status: "blocked")
        }

        private func publish(status: String) {
            self.status = status
            var localIds = Set<Int32>()
            let localRows: [Value] = localRecords.compactMap { record in
                guard localIds.insert(record.messageId).inserted else { return nil }
                return .record([
                    "id": .int(Int(record.messageId)),
                    "date": .string(DateSelectorUtil.chatFullDateFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(record.date)))),
                    "text": .string(record.text),
                ])
            }
            let remoteRows: [Value] = pagination.messages.filter { !localIds.contains($0.messageId) }.map { message in
                .record([
                    "id": .int(Int(message.messageId)),
                    "date": .string(DateSelectorUtil.chatFullDateFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(message.date)))),
                    "text": .string(message.text.isEmpty && message.media != nil ? L.voiceOver.chatFile : message.text),
                ])
            }
            state.set(.record(["status": .string(status), "rows": .list(localRows + remoteRows), "more": .bool(pagination.hasMore), "remote": .bool(peer != nil)]))
        }
    }
}
