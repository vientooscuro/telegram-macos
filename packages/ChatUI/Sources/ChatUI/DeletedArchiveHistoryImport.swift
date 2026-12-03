import DocumentXPC
import Foundation
import Postbox
import SwiftSignalKit
import TelegramCore

enum DeletedArchiveHistoryImport {
    static func restore(_ page: DocumentRelayArchivePage, into account: Account, recordId: AccountRecordId,
                        accountPeerId: PeerId, peerId: PeerId, contentSettings: ContentSettings,
                        isAllowed: @escaping () -> Bool) -> Signal<Bool, NoError> {
        guard account.id == recordId, account.peerId == accountPeerId else { return .single(false) }
        return account.postbox.transaction { transaction in
            guard isAllowed(), (transaction.getState() as? AuthorizedAccountState)?.peerId == accountPeerId,
                  let peer = transaction.getPeer(peerId),
                  DeletedArchiveLoomLibrary.archivePeer(peer: peer, cachedData: transaction.getPeerCachedData(peerId: peerId),
                                                       accountPeerId: accountPeerId, contentSettings: contentSettings) != nil else {
                return false
            }

            let restoredAt = Int32(clamping: Int64(Date().timeIntervalSince1970))
            let messages: [StoreMessage] = page.messages.compactMap { message in
                guard !message.text.isEmpty else { return nil }
                let id = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: message.messageId)
                guard transaction.getMessage(id) == nil else { return nil }
                let author = senderPeerId(message.senderId) ?? (message.outgoing ? accountPeerId : nil)
                return StoreMessage(id: id, customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: nil,
                                    timestamp: message.date, flags: message.outgoing ? [] : [.Incoming], tags: [], globalTags: [],
                                    localTags: [], forwardInfo: nil, authorId: author, text: message.text,
                                    attributes: [DeletedMessageAttribute(date: restoredAt, isSafeForMacHistory: true)], media: [])
            }

            guard isAllowed() else { return false }
            if !messages.isEmpty {
                _ = transaction.addMessages(messages, location: .Random)
            }
            return true
        }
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
