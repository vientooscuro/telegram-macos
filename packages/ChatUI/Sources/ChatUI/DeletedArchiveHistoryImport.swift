import DocumentXPC
import Foundation
import Postbox
import SwiftSignalKit
import TelegramCore

enum DeletedArchiveHistoryImport {
    static var placeholderText: String { L.chat.bookmarksUnavailable }

    enum MediaDisposition: Equatable {
        case blocked
        case skip
        case attach
        case refresh
    }

    static func restore(_ page: DocumentRelayArchivePage, into account: Account, recordId: AccountRecordId,
                        accountPeerId: PeerId, peerId: PeerId, contentSettings: ContentSettings,
                        isAllowed: @escaping () -> Bool) -> Signal<Bool, NoError> {
        return restoreFoundCount(page, into: account, recordId: recordId, accountPeerId: accountPeerId, peerId: peerId,
                            contentSettings: contentSettings, isAllowed: isAllowed) |> map { $0 != nil }
    }

    static func restoreFoundCount(_ page: DocumentRelayArchivePage, into account: Account, recordId: AccountRecordId,
                             accountPeerId: PeerId, peerId: PeerId, contentSettings: ContentSettings,
                             isAllowed: @escaping () -> Bool) -> Signal<Int?, NoError> {
        guard account.id == recordId, account.peerId == accountPeerId else { return .single(nil) }
        return account.postbox.transaction { transaction in
            guard isAllowed(), (transaction.getState() as? AuthorizedAccountState)?.peerId == accountPeerId,
                  let peer = transaction.getPeer(peerId),
                  DeletedArchiveLoomLibrary.archivePeer(peer: peer, cachedData: transaction.getPeerCachedData(peerId: peerId),
                                                       accountPeerId: accountPeerId, contentSettings: contentSettings) != nil else {
                return nil
            }

            let restoredAt = Int32(clamping: Int64(Date().timeIntervalSince1970))
            let found = page.messages.reduce(into: 0) { count, message in
                let id = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: message.messageId)
                if transaction.getMessage(id) == nil { count += 1 }
            }
            let messages: [StoreMessage] = page.messages.compactMap { message in
                let id = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: message.messageId)
                if let existing = transaction.getMessage(id) {
                    if !message.text.isEmpty, archived(existing), hasPlaceholder(existing) {
                        transaction.updateMessage(id) { current in
                            guard isAllowed(), archived(current), hasPlaceholder(current) else { return .skip }
                            return .update(StoreMessage(id: current.id, customStableId: nil, globallyUniqueId: current.globallyUniqueId,
                                groupingKey: current.groupingKey, threadId: current.threadId, timestamp: current.timestamp,
                                flags: StoreMessageFlags(current.flags), tags: current.tags, globalTags: current.globalTags,
                                localTags: current.localTags, forwardInfo: current.forwardInfo.map(StoreMessageForwardInfo.init),
                                authorId: current.author?.id, text: message.text, attributes: withoutPlaceholder(current, replacingWithServerText: true), media: current.media))
                        }
                    }
                    return nil
                }
                let author = senderPeerId(message.senderId) ?? (message.outgoing ? accountPeerId : nil)
                let placeholder = message.text.isEmpty
                return StoreMessage(id: id, customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: nil,
                                    timestamp: message.date, flags: message.outgoing ? [] : [.Incoming], tags: [], globalTags: [],
                                    localTags: [], forwardInfo: nil, authorId: author, text: placeholder ? placeholderText : message.text,
                                    attributes: [DeletedMessageAttribute(date: restoredAt, isSafeForMacHistory: true, isArchivePlaceholder: placeholder)], media: [])
            }

            guard isAllowed() else { return nil }
            if !messages.isEmpty {
                _ = transaction.addMessages(messages, location: .Random)
            }
            return found
        }
    }

    static func mediaDisposition(for messageId: Int32, resourceId: MediaResourceId, in account: Account,
                                 recordId: AccountRecordId, accountPeerId: PeerId, peerId: PeerId,
                                 contentSettings: ContentSettings, isAllowed: @escaping () -> Bool) -> Signal<MediaDisposition, NoError> {
        guard account.id == recordId, account.peerId == accountPeerId else { return .single(.blocked) }
        return account.postbox.transaction { transaction in
            guard authorized(transaction, accountPeerId: accountPeerId, peerId: peerId, contentSettings: contentSettings, isAllowed: isAllowed) else {
                return .blocked
            }
            let id = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: messageId)
            guard let current = transaction.getMessage(id) else { return .attach }
            guard archived(current) else { return .skip }
            if current.media.isEmpty { return .attach }
            return RemoteDeletedArchiveMedia.contains(resourceId, in: current) ? .refresh : .skip
        }
    }

    static func restoreMedia(_ message: DocumentRelayArchiveMessage, descriptor: DocumentRelayArchiveMedia,
                             media: Media, resourceId: MediaResourceId, into account: Account, recordId: AccountRecordId,
                             accountPeerId: PeerId, peerId: PeerId, contentSettings: ContentSettings,
                             isAllowed: @escaping () -> Bool) -> Signal<Bool, NoError> {
        guard account.id == recordId, account.peerId == accountPeerId else { return .single(false) }
        return account.postbox.transaction { transaction in
            guard authorized(transaction, accountPeerId: accountPeerId, peerId: peerId, contentSettings: contentSettings, isAllowed: isAllowed) else {
                return false
            }
            let id = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: message.messageId)
            if let existing = transaction.getMessage(id) {
                guard archived(existing) else { return false }
                if !existing.media.isEmpty { return RemoteDeletedArchiveMedia.contains(resourceId, in: existing) }
                transaction.updateMessage(id) { current in
                    guard isAllowed(), archived(current), current.media.isEmpty else { return .skip }
                    let placeholder = hasPlaceholder(current)
                    return .update(StoreMessage(id: current.id, customStableId: nil, globallyUniqueId: current.globallyUniqueId,
                        groupingKey: current.groupingKey, threadId: current.threadId, timestamp: current.timestamp,
                        flags: StoreMessageFlags(current.flags), tags: current.tags, globalTags: current.globalTags, localTags: current.localTags,
                        forwardInfo: current.forwardInfo.map(StoreMessageForwardInfo.init), authorId: current.author?.id,
                        text: placeholder ? message.text : current.text,
                        attributes: withoutPlaceholder(current, replacingWithServerText: placeholder && !message.text.isEmpty), media: [media]))
                }
                return true
            }
            guard isAllowed() else { return false }
            let author = senderPeerId(message.senderId) ?? (message.outgoing ? accountPeerId : nil)
            let restoredAt = Int32(clamping: Int64(Date().timeIntervalSince1970))
            let item = StoreMessage(id: id, customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: nil,
                timestamp: message.date, flags: message.outgoing ? [] : [.Incoming], tags: [], globalTags: [], localTags: [],
                forwardInfo: nil, authorId: author, text: message.text,
                attributes: [DeletedMessageAttribute(date: restoredAt, isSafeForMacHistory: true)], media: [media])
            _ = transaction.addMessages([item], location: .Random)
            return true
        }
    }

    private static func archived(_ message: Message) -> Bool {
        return message.attributes.contains { ($0 as? DeletedMessageAttribute)?.isSafeForMacHistory == true }
    }

    private static func hasPlaceholder(_ message: Message) -> Bool {
        return message.attributes.contains { ($0 as? DeletedMessageAttribute)?.isArchivePlaceholder == true }
    }

    private static func withoutPlaceholder(_ message: Message, replacingWithServerText: Bool = false) -> [MessageAttribute] {
        return message.attributes.map { attribute in
            if let deleted = attribute as? DeletedMessageAttribute, deleted.isArchivePlaceholder {
                if replacingWithServerText {
                    return DeletedMessageAttribute(date: deleted.date, mediaPath: deleted.mediaPath, isSafeForMacHistory: deleted.isSafeForMacHistory)
                }
                return deleted.withoutArchivePlaceholder()
            }
            return attribute
        }
    }

    private static func authorized(_ transaction: Transaction, accountPeerId: PeerId, peerId: PeerId,
                                   contentSettings: ContentSettings, isAllowed: () -> Bool) -> Bool {
        guard isAllowed(), (transaction.getState() as? AuthorizedAccountState)?.peerId == accountPeerId,
              let peer = transaction.getPeer(peerId) else { return false }
        return DeletedArchiveLoomLibrary.archivePeer(peer: peer, cachedData: transaction.getPeerCachedData(peerId: peerId),
                                                    accountPeerId: accountPeerId, contentSettings: contentSettings) != nil
    }

    private static func senderPeerId(_ value: Int64?) -> PeerId? {
        guard let value, value != 0, value != Int64.min else { return nil }
        let channelPrefix: Int64 = 1_000_000_000_000
        let namespace: PeerId.Namespace
        let id: Int64
        switch value {
        case 1 ... Int64.max:
            namespace = Namespaces.Peer.CloudUser
            id = value
        case ..<(-channelPrefix):
            namespace = Namespaces.Peer.CloudChannel
            id = -value - channelPrefix
        default:
            namespace = Namespaces.Peer.CloudGroup
            id = -value
        }
        guard id <= 0x00ff_ffff_ffff_ffff else { return nil }
        return PeerId(namespace: namespace, id: ._internalFromInt64Value(id))
    }
}
