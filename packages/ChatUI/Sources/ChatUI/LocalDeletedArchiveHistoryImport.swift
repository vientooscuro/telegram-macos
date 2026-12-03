import Foundation
import Postbox
import SwiftSignalKit
import TelegramCore

enum LocalDeletedArchiveHistoryImport {
    static func restore(_ records: [MessageSavingRecord], into account: Account, recordId: AccountRecordId,
                        accountPeerId: PeerId, peerId: PeerId, isAllowed: @escaping () -> Bool) -> Signal<Bool, NoError> {
        guard account.id == recordId, account.peerId == accountPeerId else { return .single(false) }
        let matching = records.filter { $0.kind == .deleted && $0.accountPeerId == accountPeerId.toInt64() && $0.peerId == peerId.toInt64() }
        return (Signal<[MessageSavingRecord], NoError>.single(matching)
        |> runOn(Queue.concurrentDefaultQueue())
        |> map { records in
            records.map { record in (record, LocalDeletedArchiveMedia.rebuild(record: record)) }
        }
        |> mapToSignal { prepared -> Signal<Bool, NoError> in
            account.postbox.transaction { transaction in
                guard isAllowed(), (transaction.getState() as? AuthorizedAccountState)?.peerId == accountPeerId,
                      transaction.getPeer(peerId) != nil else { return false }
                var messages: [StoreMessage] = []
                for (record, media) in prepared {
                    guard isAllowed() else { return false }
                    let id = MessageId(peerId: peerId, namespace: record.namespace, id: record.messageId)
                    let text: String
                    if media != nil, let kind = record.mediaKind, LocalDeletedArchiveMedia.isPlaceholderText(record.text, for: kind) {
                        text = ""
                    } else {
                        text = record.text
                    }
                    if let existing = transaction.getMessage(id) {
                        guard let media, existing.media.isEmpty,
                              existing.attributes.contains(where: { ($0 as? DeletedMessageAttribute)?.isSafeForMacHistory == true }) else { continue }
                        transaction.updateMessage(id) { current in
                            guard current.media.isEmpty,
                                  current.attributes.contains(where: { ($0 as? DeletedMessageAttribute)?.isSafeForMacHistory == true }) else { return .skip }
                            return .update(StoreMessage(id: current.id, customStableId: nil, globallyUniqueId: current.globallyUniqueId,
                                groupingKey: current.groupingKey, threadId: current.threadId, timestamp: current.timestamp,
                                flags: StoreMessageFlags(current.flags), tags: current.tags, globalTags: current.globalTags,
                                localTags: current.localTags, forwardInfo: nil, authorId: current.author?.id, text: text,
                                attributes: current.attributes, media: [media]))
                        }
                        continue
                    }
                    let author = record.authorId.map(PeerId.init)
                    messages.append(StoreMessage(id: id, customStableId: nil, globallyUniqueId: nil, groupingKey: nil,
                        threadId: record.topicId == 0 ? nil : record.topicId, timestamp: record.date,
                        flags: author == accountPeerId ? [] : [.Incoming], tags: [], globalTags: [], localTags: [],
                        forwardInfo: nil, authorId: author, text: text,
                        attributes: [DeletedMessageAttribute(date: record.savedAt, isSafeForMacHistory: true)],
                        media: media.map { [$0] } ?? []))
                }
                guard isAllowed() else { return false }
                if !messages.isEmpty { _ = transaction.addMessages(messages, location: .Random) }
                return true
            }
        })
    }
}
