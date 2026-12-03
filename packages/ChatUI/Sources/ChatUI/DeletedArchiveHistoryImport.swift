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
        case replace
        case conflict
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

    static func mediaDisposition(for messageId: Int32, resourceId: MediaResourceId, descriptor: DocumentRelayArchiveMedia? = nil, in account: Account,
                                 recordId: AccountRecordId, accountPeerId: PeerId, peerId: PeerId,
                                 contentSettings: ContentSettings, isAllowed: @escaping () -> Bool) -> Signal<MediaDisposition, NoError> {
        guard account.id == recordId, account.peerId == accountPeerId else { return .single(.blocked) }
        return account.postbox.transaction { transaction in
            guard authorized(transaction, accountPeerId: accountPeerId, peerId: peerId, contentSettings: contentSettings, isAllowed: isAllowed) else {
                return .blocked
            }
            let id = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: messageId)
            guard let current = transaction.getMessage(id) else { return .attach }
            return mediaDecision(current, resourceId: resourceId, descriptor: descriptor, account: account, peerId: peerId)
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
                let decision = mediaDecision(existing, resourceId: resourceId, descriptor: descriptor, account: account, peerId: peerId)
                if decision == .refresh { return true }
                guard decision == .attach || decision == .replace else { return false }
                var changed = false
                transaction.updateMessage(id) { current in
                    let decision = mediaDecision(current, resourceId: resourceId, descriptor: descriptor, account: account, peerId: peerId)
                    guard isAllowed(), decision == .attach || decision == .replace else { return .skip }
                    let placeholder = hasPlaceholder(current)
                    changed = true
                    return .update(StoreMessage(id: current.id, customStableId: nil, globallyUniqueId: current.globallyUniqueId,
                        groupingKey: current.groupingKey, threadId: current.threadId, timestamp: current.timestamp,
                        flags: StoreMessageFlags(current.flags), tags: current.tags, globalTags: current.globalTags, localTags: current.localTags,
                        forwardInfo: current.forwardInfo.map(StoreMessageForwardInfo.init), authorId: current.author?.id,
                        text: placeholder ? message.text : current.text,
                        attributes: withServerMediaProvenance(withoutPlaceholder(current, replacingWithServerText: placeholder && !message.text.isEmpty), descriptor: descriptor), media: [media]))
                }
                return changed
            }
            guard isAllowed() else { return false }
            let author = senderPeerId(message.senderId) ?? (message.outgoing ? accountPeerId : nil)
            let restoredAt = Int32(clamping: Int64(Date().timeIntervalSince1970))
            let item = StoreMessage(id: id, customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: nil,
                timestamp: message.date, flags: message.outgoing ? [] : [.Incoming], tags: [], globalTags: [], localTags: [],
                forwardInfo: nil, authorId: author, text: message.text,
                attributes: withServerMediaProvenance([DeletedMessageAttribute(date: restoredAt, isSafeForMacHistory: true)], descriptor: descriptor), media: [media])
            guard isAllowed() else { return false }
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

    private static func provenance(_ descriptor: DocumentRelayArchiveMedia?) -> ArchiveMediaProvenance? {
        guard let descriptor, descriptor.isValid, let source = descriptor.source,
              let generation = descriptor.generation, let revision = descriptor.revision else { return nil }
        return ArchiveMediaProvenance(source: source, generation: generation, revision: revision)
    }

    private static func mediaDecision(_ message: Message, resourceId: MediaResourceId, descriptor: DocumentRelayArchiveMedia?, account: Account, peerId: PeerId) -> MediaDisposition {
        guard archived(message) else { return .skip }
        if message.media.isEmpty { return .attach }
        let incoming = provenance(descriptor)
        if incoming == nil && RemoteDeletedArchiveMedia.contains(resourceId, in: message) { return .refresh }
        let marker = message.attributes.compactMap { $0 as? DeletedMessageAttribute }.first
        let current: ArchiveMediaProvenance?
        if let source = marker?.serverMediaSource, let generation = marker?.serverMediaGeneration,
           let revision = marker?.serverMediaRevision, DocumentRelayArchiveMedia.validRevision(source),
           DocumentRelayArchiveMedia.validRevision(revision), generation > 0 {
            let suffix = "-s" + source + "-v" + revision
            let owned = RemoteDeletedArchiveMedia.resource(for: message.id.id, account: account, peerId: peerId, size: 0, identitySuffix: suffix)
            current = RemoteDeletedArchiveMedia.contains(owned.id, in: message)
                ? ArchiveMediaProvenance(source: source, generation: generation, revision: revision) : nil
        } else {
            current = nil
        }
        switch ArchiveMediaProvenance.decision(isArchived: true, hasMedia: true, current: current, incoming: incoming) {
        case .replace: return .replace
        case .refresh: return .refresh
        case .attach: return .attach
        case .skip: return .skip
        case .conflict: return .conflict
        }
    }

    private static func withServerMediaProvenance(_ attributes: [MessageAttribute], descriptor: DocumentRelayArchiveMedia) -> [MessageAttribute] {
        let value = provenance(descriptor)
        return attributes.map { attribute in
            guard let deleted = attribute as? DeletedMessageAttribute else { return attribute }
            return DeletedMessageAttribute(date: deleted.date, mediaPath: deleted.mediaPath,
                isSafeForMacHistory: deleted.isSafeForMacHistory, isArchivePlaceholder: deleted.isArchivePlaceholder,
                localArchiveDatabaseId: deleted.localArchiveDatabaseId, localArchiveSequence: deleted.localArchiveSequence,
                localArchiveEventTime: deleted.localArchiveEventTime, localArchiveSourceRank: deleted.localArchiveSourceRank,
                serverMediaSource: value?.source, serverMediaGeneration: value?.generation, serverMediaRevision: value?.revision)
        }
    }

    private static func withoutPlaceholder(_ message: Message, replacingWithServerText: Bool = false) -> [MessageAttribute] {
        return message.attributes.map { attribute in
            if let deleted = attribute as? DeletedMessageAttribute, deleted.isArchivePlaceholder {
                if replacingWithServerText {
                    return DeletedMessageAttribute(date: deleted.date, mediaPath: deleted.mediaPath, isSafeForMacHistory: deleted.isSafeForMacHistory,
                        serverMediaSource: deleted.serverMediaSource, serverMediaGeneration: deleted.serverMediaGeneration, serverMediaRevision: deleted.serverMediaRevision)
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
