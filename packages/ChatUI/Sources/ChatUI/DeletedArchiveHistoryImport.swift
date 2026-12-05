import DocumentXPC
import Foundation
import Postbox
import SwiftSignalKit
import TelegramCore

enum DeletedArchiveHistoryImport {
    static var placeholderText: String { L.chat.bookmarksUnavailable }

    static func isScheduledTimestamp(_ timestamp: Int32) -> Bool {
        timestamp >= scheduleWhenOnlineTimestamp
    }

    @discardableResult
    static func removeInvalidRestoredMessages(in transaction: Transaction, peerId: PeerId) -> Int {
        let namespace = Namespaces.Message.Cloud
        let upperBound = MessageIndex.upperBound(peerId: peerId, namespace: namespace)
        let lowerBound = MessageIndex.upperBound(peerId: peerId, timestamp: scheduleWhenOnlineTimestamp - 1, namespace: namespace)
        var messages = transaction.getMessages(peerId: peerId, namespace: namespace, from: upperBound,
                                               includeFrom: false, to: lowerBound, limit: 0)
        if let lastMessage = transaction.getMessage(upperBound.id), lastMessage.index == upperBound {
            messages.append(lastMessage)
        }
        let ids = messages.compactMap { message in
            isScheduledTimestamp(message.timestamp) && archived(message) ? message.id : nil
        }
        if !ids.isEmpty {
            transaction.deleteMessages(ids, forEachMedia: nil)
        }
        return ids.count
    }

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
            let eligibleMessages = page.messages.lazy.filter { !isScheduledTimestamp($0.date) }
            let found = eligibleMessages.reduce(into: 0) { count, message in
                let id = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: message.messageId)
                if transaction.getMessage(id) == nil { count += 1 }
            }
            let messages: [StoreMessage] = eligibleMessages.compactMap { message in
                let id = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: message.messageId)
                if let existing = transaction.getMessage(id) {
                    if !message.text.isEmpty, archived(existing), hasPlaceholder(existing) {
                        transaction.updateMessage(id) { current in
                            guard isAllowed(), archived(current), hasPlaceholder(current) else { return .skip }
                            return .update(StoreMessage(id: current.id, customStableId: nil, globallyUniqueId: current.globallyUniqueId,
                                groupingKey: current.groupingKey ?? message.metadata?.groupedId, threadId: current.threadId ?? message.metadata?.threadId, timestamp: current.timestamp,
                                flags: StoreMessageFlags(current.flags), tags: current.tags, globalTags: current.globalTags,
                                localTags: current.localTags, forwardInfo: current.forwardInfo.map(StoreMessageForwardInfo.init) ?? metadataForward(message.metadata),
                                authorId: current.author?.id, text: message.text, attributes: metadataAttributes(message.metadata, peerId: peerId, preserving: withoutPlaceholder(current, replacingWithServerText: true)), media: current.media))
                        }
                    }
                    return nil
                }
                let author = senderPeerId(message.senderId) ?? (message.outgoing ? accountPeerId : nil)
                let placeholder = message.text.isEmpty
                return StoreMessage(id: id, customStableId: nil, globallyUniqueId: nil, groupingKey: message.metadata?.groupedId, threadId: message.metadata?.threadId,
                                    timestamp: message.date, flags: message.outgoing ? [] : [.Incoming], tags: [], globalTags: [],
                                    localTags: [], forwardInfo: metadataForward(message.metadata), authorId: author, text: placeholder ? placeholderText : message.text,
                                    attributes: metadataAttributes(message.metadata, peerId: peerId, preserving: [DeletedMessageAttribute(date: restoredAt, isSafeForMacHistory: true, isArchivePlaceholder: placeholder)]), media: [])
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
            guard !isScheduledTimestamp(message.date) else { return true }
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
                        groupingKey: current.groupingKey ?? (placeholder ? message.metadata?.groupedId : nil), threadId: current.threadId ?? (placeholder ? message.metadata?.threadId : nil), timestamp: current.timestamp,
                        flags: StoreMessageFlags(current.flags), tags: current.tags, globalTags: current.globalTags, localTags: current.localTags,
                        forwardInfo: current.forwardInfo.map(StoreMessageForwardInfo.init) ?? (placeholder ? metadataForward(message.metadata) : nil), authorId: current.author?.id,
                        text: placeholder ? message.text : current.text,
                        attributes: withServerMediaProvenance(placeholder ? metadataAttributes(message.metadata, peerId: peerId, preserving: withoutPlaceholder(current, replacingWithServerText: !message.text.isEmpty)) : withoutPlaceholder(current), descriptor: descriptor), media: [media]))
                }
                return changed
            }
            guard isAllowed() else { return false }
            let author = senderPeerId(message.senderId) ?? (message.outgoing ? accountPeerId : nil)
            let restoredAt = Int32(clamping: Int64(Date().timeIntervalSince1970))
            let item = StoreMessage(id: id, customStableId: nil, globallyUniqueId: nil, groupingKey: message.metadata?.groupedId, threadId: message.metadata?.threadId,
                timestamp: message.date, flags: message.outgoing ? [] : [.Incoming], tags: [], globalTags: [], localTags: [],
                forwardInfo: metadataForward(message.metadata), authorId: author, text: message.text,
                attributes: withServerMediaProvenance(metadataAttributes(message.metadata, peerId: peerId, preserving: [DeletedMessageAttribute(date: restoredAt, isSafeForMacHistory: true)]), descriptor: descriptor), media: [media])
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

    private static func metadataPeer(_ peer: DocumentRelayArchiveMetadata.Peer?) -> PeerId? {
        guard let peer else { return nil }
        let namespace: PeerId.Namespace
        switch peer.kind {
        case "user": namespace = Namespaces.Peer.CloudUser
        case "group": namespace = Namespaces.Peer.CloudGroup
        case "channel": namespace = Namespaces.Peer.CloudChannel
        default: return nil
        }
        return PeerId(namespace: namespace, id: ._internalFromInt64Value(peer.id))
    }

    private static func metadataForward(_ metadata: DocumentRelayArchiveMetadata?) -> StoreMessageForwardInfo? {
        guard let forward = metadata?.forward else { return nil }
        let source = metadataPeer(forward.sourcePeer)
        let sourceMessageId = source.flatMap { peer in forward.sourceMessageId.map { MessageId(peerId: peer, namespace: Namespaces.Message.Cloud, id: $0) } }
        let author = metadataPeer(forward.authorPeer) ?? source
        guard author != nil || forward.signature != nil else { return nil }
        return StoreMessageForwardInfo(authorId: author, sourceId: source,
                                       sourceMessageId: sourceMessageId, date: forward.date,
                                       authorSignature: forward.signature, psaType: nil, flags: [])
    }

    private static func metadataAttributes(_ metadata: DocumentRelayArchiveMetadata?, peerId: PeerId, preserving attributes: [MessageAttribute]) -> [MessageAttribute] {
        guard let metadata else { return attributes }
        var result = attributes
        if let reply = metadata.replyToMessageId {
            result.removeAll { $0 is ReplyMessageAttribute }
            result.append(ReplyMessageAttribute(messageId: MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: reply), threadMessageId: nil, quote: nil, isQuote: false, innerSubject: nil))
        }
        let entities: [MessageTextEntity] = (metadata.entities ?? []).compactMap { entity in
            let type: MessageTextEntityType
            switch entity.type {
            case "mention": type = .Mention
            case "hashtag": type = .Hashtag
            case "bot_command": type = .BotCommand
            case "url": type = .Url
            case "email": type = .Email
            case "phone": type = .PhoneNumber
            case "bank_card": type = .BankCard
            case "bold": type = .Bold
            case "italic": type = .Italic
            case "underline": type = .Underline
            case "strikethrough": type = .Strikethrough
            case "code": type = .Code
            case "pre": type = .Pre(language: entity.language)
            case "text_url": guard let url = entity.url else { return nil }; type = .TextUrl(url: url)
            case "mention_name": guard let user = entity.userId else { return nil }; type = .TextMention(peerId: PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(user)))
            case "spoiler": type = .Spoiler
            case "custom_emoji": guard let file = entity.documentId else { return nil }; type = .CustomEmoji(stickerPack: nil, fileId: file)
            case "blockquote": type = .BlockQuote(isCollapsed: entity.collapsed ?? false)
            default: return nil
            }
            return MessageTextEntity(range: entity.offset ..< entity.offset + entity.length, type: type)
        }
        if !entities.isEmpty {
            result.removeAll { $0 is TextEntitiesMessageAttribute }
            result.append(TextEntitiesMessageAttribute(entities: entities))
        }
        return result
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
