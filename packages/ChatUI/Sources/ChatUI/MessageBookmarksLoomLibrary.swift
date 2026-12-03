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
        guard let archive = AppActions.perform(.archiveLockSession, context) else { return }
        let generation = archive.state.generation
        guard canAccess(context, peerId: messageId?.peerId, generation: generation) else { return }
        let scope = BookmarkAccessScope(context: context)
        var native: [String: Any] = ["archiveGeneration": generation, "accessScope": scope]
        if let messageId { native["messageId"] = messageId }
        LoomScreens.open("chat.bookmarks", context: context, native: native, presentation: .modal, onResult: { value in
            guard let encoded = value.asString, let token = BookmarkNavigationToken(encoded), scope.permits(token.access) else { return }
            navigate(token.rowId, context: context, scope: scope, accessToken: token.access, generation: token.archiveGeneration)
        })
    }

    static func make(context: any AccountContextProtocol, editing messageId: MessageId?, initialGeneration: UInt64?, scope: BookmarkAccessScope?) -> LoomLibraries {
        let session = Session(context: context, editing: messageId, initialGeneration: initialGeneration, scope: scope ?? BookmarkAccessScope(context: context))
        let libraries = LoomLibraries([LoomTelegramLibraries.messageBookmarks])
        libraries.implementSource("messageBookmarks.state") { _, _, update in session.observe(update) }
        libraries.implementAction("messageBookmarks.edit") { args, _ in
            if let id = args.first?.asString { session.edit(id) }
        }
        libraries.implementAction("messageBookmarks.cancel") { args, _ in
            if let token = args.first?.asString { session.cancel(token) }
        }
        libraries.implementAction("messageBookmarks.save") { args, _ in
            if args.count >= 2, let tags = args[0].asString, let token = args[1].asString { session.save(tags, token: token) }
        }
        libraries.implementAction("messageBookmarks.remove") { args, _ in
            if let id = args.first?.asString { session.remove(id) }
        }
        return libraries
    }

    private static func archiveAccess(_ session: ArchiveLockSession, accountId: AccountRecordId, generation: UInt64? = nil) -> Bool {
        return BookmarkArchiveAccess.allows(session.state, accountId: accountId, generation: generation)
    }

    private static func canAccess(_ context: any AccountContextProtocol, peerId: PeerId? = nil, generation: UInt64? = nil) -> Bool {
        guard let archive = AppActions.perform(.archiveLockSession, context),
              archiveAccess(archive, accountId: context.account.id, generation: generation),
              FastSettings.messageBookmarks, context.isCurrent, !context.isFrozen,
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

    private static func navigate(_ rowId: String, context: any AccountContextProtocol, scope: BookmarkAccessScope, accessToken: UInt64, generation: UInt64) {
        guard let archive = AppActions.perform(.archiveLockSession, context), scope.permits(accessToken),
              canAccess(context, generation: generation) else { return }
        let signal = context.account.postbox.transaction { transaction -> (LocalMessageBookmark, TelegramChannelFlags)? in
            guard scope.permits(accessToken), archiveAccess(archive, accountId: context.account.id, generation: generation),
                  let bookmark = transaction.getPreferencesEntry(key: key)?.get(LocalMessageBookmarks.self)?.items.first(where: { $0.id.rowId == rowId }),
                  let peer = transaction.getPeer(bookmark.id.message.peerId) else { return nil }
            return (bookmark, (peer as? TelegramChannel)?.flags ?? [])
        }
        _ = (signal |> deliverOnMainQueue).startStandalone(next: { result in
            guard let (bookmark, flags) = result, scope.permits(accessToken), canAccess(context, peerId: bookmark.id.message.peerId, generation: generation) else { return }
            let messageId = bookmark.id.message
            if flags.contains(.isForum), let threadId = bookmark.threadId {
                guard let openTopic = ChatHistoryUIHooks.shared.openTopicAuthorized else { return }
                _ = openTopic(threadId, messageId.peerId, context, messageId, {
                    scope.permits(accessToken) && canAccess(context, peerId: messageId.peerId, generation: generation)
                }).startStandalone()
            } else {
                let location: ChatLocation
                if flags.contains(.isMonoforum), let threadId = bookmark.threadId {
                    location = .makeSaved(messageId.peerId, threadId: threadId, isMonoforum: true)
                } else {
                    location = .peer(messageId.peerId)
                }
                guard let target = ChatFocusTarget(messageId: messageId) else { return }
                ChatHistoryUIHooks.shared.navigateToChatAuthorized?(context, location, target, {
                    scope.permits(accessToken) && canAccess(context, peerId: messageId.peerId, generation: generation)
                })
            }
        })
    }

    private struct Row {
        let id: LocalMessageBookmark.ID
        let tags: [String]
        let snapshot: LocalMessageBookmark.Snapshot?

        func value(accessToken: UInt64, generation: UInt64) -> Value {
            let date = snapshot.map { DateSelectorUtil.chatFullDateFormatter.string(from: Date(timeIntervalSince1970: TimeInterval($0.messageDate))) } ?? ""
            return .record([
                "id": .string(id.rowId), "navigation": .string(BookmarkNavigationToken(rowId: id.rowId, access: accessToken, archiveGeneration: generation).value), "title": .string(snapshot?.chatTitle ?? ""), "preview": .string(snapshot?.snippet ?? ""),
                "date": .string(date), "tags": .list(tags.map(Value.string)), "tagLine": .string(tags.joined(separator: ", ")),
                "available": .bool(snapshot != nil),
            ])
        }
    }

    private final class Session {
        private static let unavailable = Value.record(["ready": .bool(false), "rows": .list([]), "tags": .list([]), "editor": .null])

        private let context: any AccountContextProtocol
        private let initialTarget: LocalMessageBookmark.ID?
        private var initialGeneration: UInt64?
        private let state = ValuePromise<Value>(Session.unavailable, ignoreRepeated: true)
        private let scope: BookmarkAccessScope
        private var visibleToken: UInt64?
        private var visibleGeneration: UInt64?
        private let initialAccessToken = Atomic<UInt64?>(value: nil)
        private var editing: LocalMessageBookmark.ID?
        private var editingToken: BookmarkEditorToken?
        private let editorRevision = Atomic<UInt64>(value: 0)
        private var triedInitialTarget = false
        private var rows: [Row] = []
        private var isReady = false
        private var writeInFlight = false

        init(context: any AccountContextProtocol, editing target: MessageId?, initialGeneration: UInt64?, scope: BookmarkAccessScope) {
            self.context = context
            self.initialTarget = target.map(LocalMessageBookmark.ID.init)
            self.initialGeneration = initialGeneration
            self.scope = scope
        }

        func observe(_ update: @escaping (Value) -> Void) -> () -> Void {
            let context = self.context
            let updates = state.get().start(next: update)
            let postbox = context.account.postbox
            let hidden = HiddenChatsContext.context(for: context.account)
            let visibility = hidden.visibilityWhenLoaded
            let locked = ChatUIHooks.shared.appIsLocked() ?? .single(true)
            let selectedAccount = context.sharedContext.activeAccounts |> map { $0.primary?.id } |> distinctUntilChanged
            let archive = AppActions.perform(.archiveLockSession, context)
            let archiveChanges: Signal<ArchiveLockSession.State?, NoError> = archive.map { $0.changes |> map(Optional.some) } ?? .single(nil)
            let scope = self.scope
            let frozen = BookmarkAccessScope.frozenStatus(context: context)
            let access = combineLatest(visibility, locked, selectedAccount, FastSettings.messageBookmarksChanged, archiveChanges, frozen)
            let items = postbox.preferencesView(keys: [key])
            |> map { $0.values[key]?.get(LocalMessageBookmarks.self)?.items ?? [] }
            |> distinctUntilChanged
            let initialAccessToken = self.initialAccessToken
            let content = combineLatest(access, items)
            |> mapToSignal { [context, initialTarget] access, items -> Signal<(rows: [Row], initialMessage: Message?, generation: UInt64, accessToken: UInt64)?, NoError> in
                let (visibility, locked, selectedAccount, enabled, archiveState, frozen) = access
                guard enabled, !locked, !frozen, selectedAccount == context.account.id, let archiveState else { return .single(nil) }
                switch archiveState.status(context.account.id) {
                case .disabled, .unlocked: break
                case .unavailable, .locked: return .single(nil)
                }
                guard let accessToken = scope.token() else { return .single(nil) }
                _ = initialAccessToken.modify { $0 ?? accessToken }
                let generation = archiveState.generation
                let visible = items.filter { visibility.isVisible($0.id.message.peerId) }
                var ids = Set(visible.lazy.filter { $0.snapshot == nil }.map { $0.id.message })
                if let target = initialTarget?.message, visibility.isVisible(target.peerId) { ids.insert(target) }
                if ids.isEmpty {
                    return .single((visible.map { Row(id: $0.id, tags: $0.tags, snapshot: $0.snapshot) }, nil, generation, accessToken))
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
                    return (rows, initialTarget.flatMap { eligibleMessage($0.message) }, generation, accessToken)
                }
            }
            let subscription = (content |> deliverOnMainQueue).start(next: { [weak self] result in
                guard let self else { return }
                self.isReady = result.map { value in
                    scope.permits(value.accessToken) && canAccess(context, generation: value.generation)
                } ?? false
                let visibility = HiddenChatsContext.context(for: context.account).currentIfLoaded
                self.rows = self.isReady ? result?.rows.filter { visibility?.isVisible($0.id.message.peerId) == true } ?? [] : []
                self.visibleToken = self.isReady ? result?.accessToken : nil
                self.visibleGeneration = self.isReady ? result?.generation : nil
                if self.isReady {
                    if self.initialGeneration == nil { self.initialGeneration = result?.generation }
                    if let initialGeneration = self.initialGeneration, result?.generation != initialGeneration {
                        self.triedInitialTarget = true
                    }
                    if let initialToken = initialAccessToken.with({ $0 }), result?.accessToken != initialToken {
                        self.triedInitialTarget = true
                    }
                    if !self.triedInitialTarget, let initialMessage = result?.initialMessage, visibility?.isVisible(initialMessage.id.peerId) == true {
                        self.editing = self.initialTarget
                        if let id = self.initialTarget, let result {
                            let navigation = BookmarkNavigationToken(rowId: id.rowId, access: result.accessToken, archiveGeneration: result.generation)
                            self.openEditor(id, token: navigation)
                        }
                    }
                    if let id = self.editing,
                       visibility?.isVisible(id.message.peerId) != true || (!self.rows.contains(where: { $0.id == id }) && result?.initialMessage?.id != id.message) || self.editingToken.map({ !scope.permits($0.navigation.access) || $0.navigation.archiveGeneration != result?.generation }) != false {
                        self.closeEditor()
                    }
                } else {
                    self.closeEditor()
                }
                if self.isReady { self.triedInitialTarget = true }
                self.publish()
            })
            return { updates.dispose(); subscription.dispose() }
        }

        private func valid(_ token: BookmarkNavigationToken, peerId: PeerId) -> Bool {
            guard let archive = AppActions.perform(.archiveLockSession, context) else { return false }
            return token.isCurrent(rowId: token.rowId, archiveGeneration: archive.state.generation, permits: scope.permits)
                && canAccess(context, peerId: peerId, generation: token.archiveGeneration)
        }

        func edit(_ encoded: String) {
            guard let token = BookmarkNavigationToken(encoded),
                  let row = rows.first(where: { $0.id.rowId == token.rowId }),
                  valid(token, peerId: row.id.message.peerId) else { return }
            openEditor(row.id, token: token)
            publish()
        }

        private func openEditor(_ id: LocalMessageBookmark.ID, token: BookmarkNavigationToken) {
            let revision = editorRevision.modify { $0 &+ 1 }
            editing = id
            editingToken = BookmarkEditorToken(navigation: token, revision: revision)
        }

        private func closeEditor() {
            _ = editorRevision.modify { $0 &+ 1 }
            editing = nil
            editingToken = nil
        }

        func cancel(_ encoded: String) {
            guard let token = BookmarkEditorToken(encoded), token == editingToken,
                  let id = editing, valid(token.navigation, peerId: id.message.peerId) else { return }
            closeEditor()
            publish()
        }

        func save(_ tags: String, token encoded: String) {
            guard let token = BookmarkEditorToken(encoded), token == editingToken,
                  let id = editing, token.navigation.rowId == id.rowId, valid(token.navigation, peerId: id.message.peerId) else { return }
            let tags = LocalMessageBookmarks.tags(in: tags)
            let refreshSnapshot = id == initialTarget
            update(id, token: token.navigation, editor: token) { transaction, bookmarks in
                let existing = bookmarks.items.first { $0.id == id }
                if let existing, !refreshSnapshot, existing.snapshot != nil {
                    return bookmarks.upsert(.init(id: id, threadId: existing.threadId, tags: tags))
                }
                let peerId = id.message.peerId
                guard let peer = transaction.getPeer(peerId),
                      let message = transaction.getMessage(id.message),
                      isEligible(message, peer: peer, cachedData: transaction.getPeerCachedData(peerId: peerId)) else {
                    guard let existing else { return false }
                    return bookmarks.upsert(.init(id: id, threadId: existing.threadId, tags: tags))
                }
                return bookmarks.upsert(.init(id: id, threadId: message.threadId, tags: tags, snapshot: snapshot(for: message, peer: peer)))
            }
        }

        func remove(_ encoded: String) {
            guard let token = BookmarkNavigationToken(encoded),
                  let row = rows.first(where: { $0.id.rowId == token.rowId }),
                  valid(token, peerId: row.id.message.peerId) else { return }
            update(row.id, token: token) { _, bookmarks in
                bookmarks.remove(row.id)
                return true
            }
        }

        private func update(_ id: LocalMessageBookmark.ID, token: BookmarkNavigationToken, editor: BookmarkEditorToken? = nil, _ change: @escaping (Transaction, inout LocalMessageBookmarks) -> Bool) {
            let context = self.context
            guard !writeInFlight, let archive = AppActions.perform(.archiveLockSession, context) else { return }
            let generation = token.archiveGeneration
            let accessToken = token.access
            guard token.rowId == id.rowId, valid(token, peerId: id.message.peerId) else { return }
            writeInFlight = true
            let visibility = HiddenChatsContext.context(for: context.account)
            let scope = self.scope
            let editorRevision = self.editorRevision
            let signal = context.account.postbox.transaction { transaction -> Bool in
                guard editor.map({ value in editorRevision.with { $0 == value.revision } }) ?? true,
                      scope.permits(accessToken), !context.isFrozen, FastSettings.messageBookmarks, archiveAccess(archive, accountId: context.account.id, generation: generation),
                      visibility.currentIfLoaded?.isVisible(id.message.peerId) == true else { return false }
                let entry = transaction.getPreferencesEntry(key: key)
                let stored = entry?.get(LocalMessageBookmarks.self)
                guard entry == nil || stored != nil else { return false }
                let iosSource = entry?.get(ForkMessageBookmarks.self)
                let isIOS = entry == nil || iosSource.flatMap { PreferencesEntry($0) }?.data == entry?.data
                if let entry, let stored {
                    let macData = PreferencesEntry(stored)?.data
                    guard isIOS || macData == entry.data else { return false }
                }
                var bookmarks = stored ?? LocalMessageBookmarks()
                if isIOS { bookmarks.preferIOSForEmpty() }
                guard change(transaction, &bookmarks), editor.map({ value in editorRevision.with { $0 == value.revision } }) ?? true,
                      scope.permits(accessToken), !context.isFrozen,
                      archiveAccess(archive, accountId: context.account.id, generation: generation) else { return false }
                let replacement: PreferencesEntry?
                if isIOS {
                    guard let ios = ForkMessageBookmarks(bookmarks) else { return false }
                    replacement = PreferencesEntry(ios)
                } else {
                    replacement = PreferencesEntry(bookmarks)
                }
                guard let replacement else { return false }
                transaction.updatePreferencesEntry(key: key) { _ in replacement }
                return true
            }
            _ = (signal |> deliverOnMainQueue).startStandalone(next: { [weak self] didChange in
                guard let self else { return }
                self.writeInFlight = false
                if didChange, scope.permits(accessToken), canAccess(context, peerId: id.message.peerId, generation: generation), self.editing == id, self.editingToken == editor {
                    self.closeEditor()
                    self.publish()
                }
            })
        }

        private func publish() {
            guard isReady, let accessToken = visibleToken, let generation = visibleGeneration,
                  scope.permits(accessToken), canAccess(context, generation: generation) else { state.set(Self.unavailable); return }
            let tags = Set(rows.flatMap(\.tags)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            let editor: Value
            if let id = editing, let token = editingToken, valid(token.navigation, peerId: id.message.peerId) {
                let row = rows.first { $0.id == id }
                editor = .record(["id": .string(id.rowId), "token": .string(token.value), "tags": .string(row?.tags.joined(separator: ", ") ?? ""), "existing": .bool(row != nil)])
            } else {
                editor = .null
            }
            state.set(.record(["ready": .bool(true), "rows": .list(rows.map { $0.value(accessToken: accessToken, generation: generation) }), "tags": .list(tags.map(Value.string)), "editor": editor]))
        }
    }
}

private extension LocalMessageBookmark.ID {
    init(_ id: MessageId) {
        self.init(peerId: id.peerId.toInt64(), namespace: id.namespace, messageId: id.id)
    }

    var message: MessageId { MessageId(peerId: PeerId(peerId), namespace: namespace, id: messageId) }
}
