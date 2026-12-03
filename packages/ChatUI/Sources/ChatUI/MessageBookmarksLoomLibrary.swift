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
import TelegramUtils

enum MessageBookmarksLoomLibrary {
    private static let key = applicationSpecificPreferencesKey(28)

    static func canBookmark(_ message: Message, cachedData: CachedPeerData?, context: any AccountContextProtocol) -> Bool {
        canAccess(context, peerId: message.id.peerId) && isEligible(message, peer: message.peers[message.id.peerId], cachedData: cachedData)
    }

    static func open(context: any AccountContextProtocol, editing messageId: MessageId? = nil) {
        guard canAccess(context, peerId: messageId?.peerId) else { return }
        let native: [String: Any] = messageId.map { ["messageId": $0] } ?? [:]
        LoomScreens.open("chat.bookmarks", context: context, native: native, presentation: .modal, onResult: { value in
            guard let rowId = value.asString else { return }
            navigate(rowId, context: context)
        })
    }

    static func make(context: any AccountContextProtocol, editing messageId: MessageId?) -> LoomLibraries {
        let session = Session(context: context, editing: messageId)
        let libraries = LoomLibraries([LoomTelegramLibraries.messageBookmarks])
        libraries.implementSource("messageBookmarks.state") { _, _, update in session.observe(update) }
        libraries.implementAction("messageBookmarks.edit") { args, _ in
            if let id = args.first?.asString { session.edit(id) }
        }
        libraries.implementAction("messageBookmarks.cancel") { _, _ in session.cancel() }
        libraries.implementAction("messageBookmarks.save") { args, _ in
            if let tags = args.first?.asString { session.save(tags) }
        }
        libraries.implementAction("messageBookmarks.remove") { args, _ in
            if let id = args.first?.asString { session.remove(id) }
        }
        return libraries
    }

    private static func canAccess(_ context: any AccountContextProtocol, peerId: PeerId? = nil) -> Bool {
        guard FastSettings.messageBookmarks, context.isCurrent, !context.isFrozen,
              ChatUIHooks.shared.appIsLockedValue() == false,
              let visibility = HiddenChatsContext.context(for: context.account).currentIfLoaded else { return false }
        return peerId.map(visibility.isVisible) ?? true
    }

    private static func isEligible(_ message: Message, peer: Peer?, cachedData: CachedPeerData?) -> Bool {
        guard message.id.namespace == Namespaces.Message.Cloud,
              message.id.peerId.namespace != Namespaces.Peer.SecretChat,
              !message.isCopyProtected(), !message.containsSecretMedia, !message.shouldDrawSecretMediaBlur else { return false }
        if let user = cachedData as? CachedUserData {
            return ForkCopyProtectionBypass.enabled || !user.flags.contains(.copyProtectionEnabled) && !user.flags.contains(.myCopyProtectionEnabled)
        }
        return peer?.isCopyProtectionEnabled != true
    }

    private static func snapshot(for message: Message, peer: Peer?) -> LocalMessageBookmark.Snapshot {
        let richText = message.attributes.compactMap { $0 as? RichTextMessageAttribute }.first
        let text = richText.map { richTextPlainPreview(from: $0.instantPage).text } ?? message.text
        return .init(chatTitle: peer?.displayTitle ?? "", text: text.isEmpty ? message.text : text, messageDate: message.timestamp)
    }

    private static func navigate(_ rowId: String, context: any AccountContextProtocol) {
        guard canAccess(context) else { return }
        let signal = context.account.postbox.transaction { transaction -> (LocalMessageBookmark, TelegramChannelFlags)? in
            guard let bookmark = transaction.getPreferencesEntry(key: key)?.get(LocalMessageBookmarks.self)?.items.first(where: { $0.id.rowId == rowId }),
                  let peer = transaction.getPeer(bookmark.id.message.peerId) else { return nil }
            return (bookmark, (peer as? TelegramChannel)?.flags ?? [])
        }
        _ = (signal |> deliverOnMainQueue).startStandalone(next: { result in
            guard let (bookmark, flags) = result, canAccess(context, peerId: bookmark.id.message.peerId) else { return }
            let messageId = bookmark.id.message
            if flags.contains(.isForum), let threadId = bookmark.threadId {
                _ = ChatHistoryUIHooks.shared.openTopic(threadId, messageId.peerId, context, messageId).startStandalone()
            } else {
                let location: ChatLocation
                if flags.contains(.isMonoforum), let threadId = bookmark.threadId {
                    location = .makeSaved(messageId.peerId, threadId: threadId, isMonoforum: true)
                } else {
                    location = .peer(messageId.peerId)
                }
                ChatUIHooks.shared.navigateToChatWithFocus(nil, context, location, ChatFocusTarget(messageId: messageId), nil)
            }
        })
    }

    private struct Row {
        let id: LocalMessageBookmark.ID
        let tags: [String]
        let snapshot: LocalMessageBookmark.Snapshot?

        var value: Value {
            let date = snapshot.map { DateSelectorUtil.chatFullDateFormatter.string(from: Date(timeIntervalSince1970: TimeInterval($0.messageDate))) } ?? ""
            return .record([
                "id": .string(id.rowId), "title": .string(snapshot?.chatTitle ?? ""), "preview": .string(snapshot?.snippet ?? ""),
                "date": .string(date), "tags": .list(tags.map(Value.string)), "tagLine": .string(tags.joined(separator: ", ")),
                "available": .bool(snapshot != nil),
            ])
        }
    }

    private final class Session {
        private static let unavailable = Value.record(["ready": .bool(false), "rows": .list([]), "tags": .list([]), "editor": .null])

        private let context: any AccountContextProtocol
        private let initialTarget: LocalMessageBookmark.ID?
        private let state = ValuePromise<Value>(Session.unavailable, ignoreRepeated: true)
        private var editing: LocalMessageBookmark.ID?
        private var triedInitialTarget = false
        private var rows: [Row] = []
        private var isReady = false
        private var writeInFlight = false

        init(context: any AccountContextProtocol, editing target: MessageId?) {
            self.context = context
            self.initialTarget = target.map(LocalMessageBookmark.ID.init)
        }

        func observe(_ update: @escaping (Value) -> Void) -> () -> Void {
            let updates = state.get().start(next: update)
            let postbox = context.account.postbox
            let visibility = HiddenChatsContext.context(for: context.account).currentWhenLoaded
            let locked = ChatUIHooks.shared.appIsLocked() ?? .single(true)
            let selectedAccount = context.sharedContext.activeAccounts |> map { $0.primary?.id } |> distinctUntilChanged
            let access = combineLatest(visibility, locked, selectedAccount, FastSettings.messageBookmarksChanged)
            let items = postbox.preferencesView(keys: [key])
            |> map { $0.values[key]?.get(LocalMessageBookmarks.self)?.items ?? [] }
            |> distinctUntilChanged
            let content = combineLatest(access, items)
            |> mapToSignal { [context, initialTarget] access, items -> Signal<(rows: [Row], initialMessage: Message?)?, NoError> in
                let (visibility, locked, selectedAccount, enabled) = access
                guard enabled, !locked, selectedAccount == context.account.id else { return .single(nil) }
                let visible = items.filter { visibility.isVisible($0.id.message.peerId) }
                var ids = Set(visible.lazy.filter { $0.snapshot == nil }.map { $0.id.message })
                if let target = initialTarget?.message, visibility.isVisible(target.peerId) { ids.insert(target) }
                if ids.isEmpty {
                    return .single((visible.map { Row(id: $0.id, tags: $0.tags, snapshot: $0.snapshot) }, nil))
                }
                let messagesKey = PostboxViewKey.messages(ids)
                let peers = Set(ids.map(\.peerId)).map { PostboxViewKey.peer(peerId: $0, components: [.cachedData]) }
                return postbox.combinedView(keys: [messagesKey] + peers)
                |> map { view in
                    let messages = (view.views[messagesKey] as? MessagesView)?.messages ?? [:]
                    func eligibleMessage(_ id: MessageId) -> Message? {
                        let peerView = view.views[.peer(peerId: id.peerId, components: [.cachedData])] as? PeerView
                        guard let message = messages[id],
                              isEligible(message, peer: peerView?.peers[id.peerId], cachedData: peerView?.cachedData) else { return nil }
                        return message
                    }
                    let rows = visible.map { bookmark in
                        let recorded = bookmark.snapshot ?? eligibleMessage(bookmark.id.message).map { message in
                            snapshot(for: message, peer: message.peers[message.id.peerId])
                        }
                        return Row(id: bookmark.id, tags: bookmark.tags, snapshot: recorded)
                    }
                    return (rows, initialTarget.flatMap { eligibleMessage($0.message) })
                }
            }
            let subscription = (content |> deliverOnMainQueue).start(next: { [weak self] result in
                guard let self else { return }
                self.isReady = result != nil && canAccess(context)
                let visibility = HiddenChatsContext.context(for: context.account).currentIfLoaded
                self.rows = self.isReady ? result?.rows.filter { visibility?.isVisible($0.id.message.peerId) == true } ?? [] : []
                if self.isReady {
                    if !self.triedInitialTarget, let initialMessage = result?.initialMessage, visibility?.isVisible(initialMessage.id.peerId) == true {
                        self.editing = self.initialTarget
                    }
                    if let id = self.editing,
                       visibility?.isVisible(id.message.peerId) != true || (!self.rows.contains(where: { $0.id == id }) && result?.initialMessage?.id != id.message) {
                        self.editing = nil
                    }
                } else {
                    self.editing = nil
                }
                self.triedInitialTarget = true
                self.publish()
            })
            return { updates.dispose(); subscription.dispose() }
        }

        func edit(_ rowId: String) {
            guard let row = rows.first(where: { $0.id.rowId == rowId }),
                  canAccess(context, peerId: row.id.message.peerId) else { return }
            editing = row.id
            publish()
        }

        func cancel() {
            editing = nil
            publish()
        }

        func save(_ tags: String) {
            guard let id = editing else { return }
            let tags = LocalMessageBookmarks.tags(in: tags)
            let refreshSnapshot = id == initialTarget
            update(id) { transaction, bookmarks in
                let existing = bookmarks.items.first { $0.id == id }
                if let existing, !refreshSnapshot, existing.snapshot != nil {
                    bookmarks.upsert(.init(id: id, threadId: existing.threadId, tags: tags))
                    return true
                }
                let peerId = id.message.peerId
                let peer = transaction.getPeer(peerId)
                guard let message = transaction.getMessage(id.message),
                      isEligible(message, peer: peer, cachedData: transaction.getPeerCachedData(peerId: peerId)) else {
                    guard let existing else { return false }
                    bookmarks.upsert(.init(id: id, threadId: existing.threadId, tags: tags))
                    return true
                }
                bookmarks.upsert(.init(id: id, threadId: message.threadId, tags: tags, snapshot: snapshot(for: message, peer: peer)))
                return true
            }
        }

        func remove(_ rowId: String) {
            guard let row = rows.first(where: { $0.id.rowId == rowId }) else { return }
            update(row.id) { _, bookmarks in
                bookmarks.remove(row.id)
                return true
            }
        }

        private func update(_ id: LocalMessageBookmark.ID, _ change: @escaping (Transaction, inout LocalMessageBookmarks) -> Bool) {
            guard !writeInFlight, canAccess(context, peerId: id.message.peerId) else { return }
            writeInFlight = true
            let visibility = HiddenChatsContext.context(for: context.account)
            let signal = context.account.postbox.transaction { transaction -> Bool in
                guard FastSettings.messageBookmarks, visibility.currentIfLoaded?.isVisible(id.message.peerId) == true else { return false }
                let entry = transaction.getPreferencesEntry(key: key)
                let stored = entry?.get(LocalMessageBookmarks.self)
                guard entry == nil || stored != nil else { return false }
                var bookmarks = stored ?? LocalMessageBookmarks()
                guard change(transaction, &bookmarks) else { return false }
                transaction.updatePreferencesEntry(key: key) { _ in PreferencesEntry(bookmarks) }
                return true
            }
            _ = (signal |> deliverOnMainQueue).startStandalone(next: { [weak self] didChange in
                guard let self else { return }
                self.writeInFlight = false
                if didChange, self.editing == id { self.cancel() }
            })
        }

        private func publish() {
            guard isReady else { state.set(Self.unavailable); return }
            let tags = Set(rows.flatMap(\.tags)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            let editor: Value = editing.map { id in
                let row = rows.first { $0.id == id }
                return .record(["id": .string(id.rowId), "tags": .string(row?.tags.joined(separator: ", ") ?? ""), "existing": .bool(row != nil)])
            } ?? .null
            state.set(.record(["ready": .bool(true), "rows": .list(rows.map(\.value)), "tags": .list(tags.map(Value.string)), "editor": editor]))
        }
    }
}

private extension LocalMessageBookmark.ID {
    init(_ id: MessageId) {
        self.init(peerId: id.peerId.toInt64(), namespace: id.namespace, messageId: id.id)
    }

    var message: MessageId { MessageId(peerId: PeerId(peerId), namespace: namespace, id: messageId) }
}
