import Foundation
import InAppSettings
import Postbox
import SwiftSignalKit
import TelegramCore

enum LocalDeletedArchiveHistoryImport {
    enum JournalResult {
        case complete
        case unavailable(Int64?, Int64?, String?)
        case blocked
    }

    static func restoreJournal(into account: Account, recordId: AccountRecordId, accountPeerId: PeerId,
                               peerId: PeerId, after cursor: Int64? = nil, through: Int64? = nil, databaseId: String? = nil, isAllowed: @escaping () -> Bool) -> Signal<JournalResult, NoError> {
        func restorePage(_ cursor: Int64?, _ through: Int64?, _ expectedDatabaseId: String?) -> Signal<JournalResult, NoError> {
            return (Signal<Int64?, NoError>.single(cursor)
            |> runOn(Queue.concurrentDefaultQueue())
            |> map { cursor in
                LocalDeletedMessagesJournal.shared.page(account: accountPeerId.toInt64(), peer: peerId.toInt64(), after: cursor, through: through)
            }
            |> mapToSignal { result -> Signal<JournalResult, NoError> in
                guard isAllowed() else { return .single(.blocked) }
                guard case let .success(page) = result else { return .single(.unavailable(cursor, through, expectedDatabaseId)) }
                guard expectedDatabaseId == nil || expectedDatabaseId == page.databaseId else { return .single(.unavailable(nil, nil, nil)) }
                return restore(page.records, into: account, recordId: recordId, accountPeerId: accountPeerId, peerId: peerId, databaseId: page.databaseId, sequences: page.sequences, eventTimes: page.eventTimes, sourceRanks: page.sourceRanks, isAllowed: isAllowed)
                |> mapToSignal { success -> Signal<JournalResult, NoError> in
                    guard success else { return .single(.blocked) }
                    guard let next = page.nextCursor else { return .single(.complete) }
                    return restorePage(next, page.through, page.databaseId)
                }
            })
        }
        return restorePage(cursor, through, databaseId)
    }

    static func restore(_ records: [MessageSavingRecord], into account: Account, recordId: AccountRecordId,
                        accountPeerId: PeerId, peerId: PeerId, databaseId: String? = nil, sequences: [Int64]? = nil, eventTimes: [Int32]? = nil, sourceRanks: [Int32]? = nil,
                        isAllowed: @escaping () -> Bool) -> Signal<Bool, NoError> {
        guard account.id == recordId, account.peerId == accountPeerId else { return .single(false) }
        guard (sequences == nil || sequences?.count == records.count), (eventTimes == nil || eventTimes?.count == records.count),
              (sourceRanks == nil || sourceRanks?.count == records.count) else { return .single(false) }
        var seen = Set<MessageId>()
        let matching = Array(records.enumerated().reversed().filter { _, record in
            record.kind == .deleted && record.accountPeerId == accountPeerId.toInt64() && record.peerId == peerId.toInt64()
                && !Namespaces.Message.allScheduled.contains(record.namespace)
                && !DeletedArchiveHistoryImport.isScheduledTimestamp(record.date)
                && seen.insert(MessageId(peerId: peerId, namespace: record.namespace, id: record.messageId)).inserted
        }.reversed())
        return (Signal<[(offset: Int, element: MessageSavingRecord)], NoError>.single(matching)
        |> runOn(Queue.concurrentDefaultQueue())
        |> map { records in
            records.map { item in (item.element, sequences?[item.offset], eventTimes?[item.offset] ?? item.element.savedAt,
                                  sourceRanks?[item.offset] ?? 2, LocalDeletedArchiveMedia.rebuild(record: item.element)) }
        }
        |> mapToSignal { prepared -> Signal<Bool, NoError> in
            account.postbox.transaction { transaction in
                guard isAllowed(), (transaction.getState() as? AuthorizedAccountState)?.peerId == accountPeerId,
                      transaction.getPeer(peerId) != nil else { return false }
                var messages: [StoreMessage] = []
                for (record, sequence, eventTime, sourceRank, media) in prepared {
                    guard isAllowed() else { return false }
                    let id = MessageId(peerId: peerId, namespace: record.namespace, id: record.messageId)
                    let text: String
                    if media != nil && record.isSyntheticText {
                        text = ""
                    } else {
                        text = record.text
                    }
                    if let existing = transaction.getMessage(id) {
                        guard existing.attributes.contains(where: { ($0 as? DeletedMessageAttribute)?.isSafeForMacHistory == true }) else { continue }
                        transaction.updateMessage(id) { current in
                            guard current.attributes.contains(where: { ($0 as? DeletedMessageAttribute)?.isSafeForMacHistory == true }) else { return .skip }
                            let resolvedMedia = current.media.isEmpty ? media.map { [$0] } ?? [] : current.media
                            guard let marker = current.attributes.compactMap({ $0 as? DeletedMessageAttribute }).first else { return .skip }
                            let hadPlaceholder = marker.isArchivePlaceholder
                            let hasNewMedia = current.media.isEmpty && !resolvedMedia.isEmpty
                            let newerLocal: Bool
                            if let databaseId, let sequence, let previous = marker.localArchiveSequence,
                               let previousTime = marker.localArchiveEventTime, let previousRank = marker.localArchiveSourceRank {
                                newerLocal = databaseId == marker.localArchiveDatabaseId &&
                                    (eventTime > previousTime || (eventTime == previousTime && sourceRank > previousRank) ||
                                     (eventTime == previousTime && sourceRank == previousRank && sequence > previous))
                            } else {
                                newerLocal = false
                            }
                            let canReplaceText = hadPlaceholder || newerLocal
                            let resolvedText: String
                            if !text.isEmpty && canReplaceText {
                                resolvedText = text
                            } else if hadPlaceholder && hasNewMedia {
                                resolvedText = ""
                            } else {
                                resolvedText = current.text
                            }
                            let resolvesPlaceholder = hadPlaceholder && ((!text.isEmpty && !record.isSyntheticText && canReplaceText) || hasNewMedia)
                            let updateProvenance = newerLocal || (hadPlaceholder && !text.isEmpty && !record.isSyntheticText) || resolvesPlaceholder
                            let attributes = current.attributes.map { attribute -> MessageAttribute in
                                guard updateProvenance, let deleted = attribute as? DeletedMessageAttribute else { return attribute }
                                return DeletedMessageAttribute(date: deleted.date, mediaPath: deleted.mediaPath,
                                    isSafeForMacHistory: deleted.isSafeForMacHistory,
                                    isArchivePlaceholder: resolvesPlaceholder ? false : deleted.isArchivePlaceholder,
                                    localArchiveDatabaseId: databaseId, localArchiveSequence: sequence, localArchiveEventTime: eventTime, localArchiveSourceRank: sourceRank,
                                    serverMediaSource: deleted.serverMediaSource, serverMediaGeneration: deleted.serverMediaGeneration, serverMediaRevision: deleted.serverMediaRevision)
                            }
                            guard current.text != resolvedText || hasNewMedia || resolvesPlaceholder || newerLocal else { return .skip }
                            return .update(StoreMessage(id: current.id, customStableId: nil, globallyUniqueId: current.globallyUniqueId,
                                groupingKey: current.groupingKey, threadId: current.threadId, timestamp: current.timestamp,
                                flags: StoreMessageFlags(current.flags), tags: current.tags, globalTags: current.globalTags,
                                localTags: current.localTags, forwardInfo: current.forwardInfo.map(StoreMessageForwardInfo.init), authorId: current.author?.id, text: resolvedText,
                                attributes: attributes, media: resolvedMedia))
                        }
                        continue
                    }
                    let author = record.authorId.map(PeerId.init)
                    let placeholder = media == nil && (text.isEmpty || record.isSyntheticText)
                    messages.append(StoreMessage(id: id, customStableId: nil, globallyUniqueId: nil, groupingKey: nil,
                        threadId: record.topicId == 0 ? nil : record.topicId, timestamp: record.date,
                        flags: author == accountPeerId ? [] : [.Incoming], tags: [], globalTags: [], localTags: [],
                        forwardInfo: nil, authorId: author, text: text.isEmpty && placeholder ? L.chat.bookmarksUnavailable : text,
                        attributes: [DeletedMessageAttribute(date: record.savedAt, isSafeForMacHistory: true, isArchivePlaceholder: placeholder,
                            localArchiveDatabaseId: databaseId, localArchiveSequence: sequence, localArchiveEventTime: eventTime, localArchiveSourceRank: sourceRank)],
                        media: media.map { [$0] } ?? []))
                }
                guard isAllowed() else { return false }
                if !messages.isEmpty { _ = transaction.addMessages(messages, location: .Random) }
                return true
            }
        })
    }
}
