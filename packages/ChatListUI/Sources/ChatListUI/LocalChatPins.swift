import Foundation
import InAppSettings
import Postbox
import SwiftSignalKit
import TelegramCore

public struct LocalChatPins: Codable {
    private static let key = applicationSpecificPreferencesKey(27)
    let peerIds: [Int64]

    private var peers: [PeerId] {
        peerIds.map { PeerId($0) }
    }

    static func contains(_ peerId: PeerId, transaction: Transaction) -> Bool {
        FastSettings.pinBeyondLimit && stored(transaction).contains(peerId)
    }

    private static func stored(_ transaction: Transaction) -> [PeerId] {
        transaction.getPreferencesEntry(key: key)?.get(Self.self)?.peers ?? []
    }

    private static func update(_ transaction: Transaction, _ transform: ([PeerId]) -> [PeerId]) {
        let current = stored(transaction)
        let updated = transform(current)
        guard updated != current else { return }
        transaction.updatePreferencesEntry(key: key) { _ in
            PreferencesEntry(Self(peerIds: updated.map { $0.toInt64() }))
        }
    }

    static func items(account: Account, engine: TelegramEngine) -> Signal<[EngineChatList.Item], NoError> {
        let pinnedIds = account.postbox.preferencesView(keys: [key])
        |> map { $0.values[key]?.get(Self.self)?.peers ?? [] }
        |> distinctUntilChanged
        return combineLatest(FastSettings.pinBeyondLimitChanged, pinnedIds)
        |> mapToSignal { enabled, ids -> Signal<[EngineChatList.Item], NoError> in
            guard enabled, !ids.isEmpty else { return .single([]) }
            let groups = engine.data.subscribe(EngineDataMap(ids.map(TelegramEngine.EngineData.Item.Messages.ChatListGroup.init(id:))))
            return combineLatest(groups, engine.messages.bananaChatListItems(pinnedPeerIds: ids))
            |> map { groups, items in
                let archived = ids.filter { (groups[$0] ?? nil) == .archive }
                if !archived.isEmpty {
                    _ = account.postbox.transaction { transaction in
                        let stillArchived = Set(archived.filter { transaction.getPeerChatListIndex($0)?.0 == Namespaces.PeerGroup.archive })
                        update(transaction) { $0.filter { !stillArchived.contains($0) } }
                    }.startStandalone()
                }
                return items.filter { item in
                    guard case let .chatList(id) = item.id else { return false }
                    return (groups[id] ?? nil) == .root
                }
            }
        }
    }

    static func toggle(account: Account, engine: TelegramEngine, location: TogglePeerChatPinnedLocation, peerId: PeerId) -> Signal<TogglePeerChatPinnedResult, NoError> {
        let item = PinnedItemId.peer(peerId)
        guard case .group(.root) = location, FastSettings.pinBeyondLimit else {
            return engine.peers.toggleItemPinned(location: location, itemId: item)
        }
        return account.postbox.transaction { transaction -> Bool in
            guard contains(peerId, transaction: transaction), !transaction.getPinnedItemIds(groupId: .root).contains(item) else { return false }
            update(transaction) { $0.filter { $0 != peerId } }
            return true
        }
        |> mapToSignal { removedLocally -> Signal<TogglePeerChatPinnedResult, NoError> in
            if removedLocally { return .single(.done) }
            return engine.peers.toggleItemPinned(location: location, itemId: item)
            |> mapToSignal { result in
                account.postbox.transaction { transaction -> TogglePeerChatPinnedResult in
                    switch result {
                    case .done:
                        update(transaction) { $0.filter { $0 != peerId } }
                        return .done
                    case .limitExceeded:
                        guard FastSettings.pinBeyondLimit, transaction.getPeerChatListIndex(peerId)?.0 == .root else { return result }
                        update(transaction) { [peerId] + $0.filter { $0 != peerId } }
                        return .done
                    }
                }
            }
        }
    }

    public static func reorder(account: Account, item: PinnedItemId, reference: PinnedItemId?, down: Bool) -> Signal<Bool, NoError> {
        account.postbox.transaction { transaction -> Bool in
            let serverPins = transaction.getPinnedItemIds(groupId: .root)
            guard case let .peer(peerId) = item, !serverPins.contains(item), contains(peerId, transaction: transaction) else { return false }
            update(transaction) { current in
                var peers = current.filter { $0 != peerId }
                if case let .peer(referenceId)? = reference, let index = peers.firstIndex(of: referenceId), !serverPins.contains(.peer(referenceId)) {
                    peers.insert(peerId, at: down ? index + 1 : index)
                } else if reference != nil || !down {
                    peers.insert(peerId, at: 0)
                } else {
                    peers.append(peerId)
                }
                return peers
            }
            return true
        }
    }

    static func merge(_ localItems: [EngineChatList.Item], into list: EngineChatList) -> EngineChatList {
        guard !list.hasLater, !localItems.isEmpty else { return list }
        var nextPin = 0
        var pinnedIds: Set<EngineChatList.Item.Id> = []
        for item in list.items {
            if case let .chatList(index) = item.index, let pin = index.pinningIndex {
                nextPin = max(nextPin, Int(pin) + 1)
                pinnedIds.insert(item.id)
            }
        }
        var promoted: [EngineChatList.Item] = []
        var promotedIds: Set<EngineChatList.Item.Id> = []
        for item in localItems.sorted(by: { $0.index > $1.index }) {
            guard !pinnedIds.contains(item.id), case let .chatList(index) = item.index, let pin = UInt16(exactly: nextPin), promotedIds.insert(item.id).inserted else { continue }
            promoted.append(item.withLocalPinIndex(.init(pinningIndex: pin, messageIndex: index.messageIndex)))
            nextPin += 1
        }
        guard !promoted.isEmpty else { return list }
        let items = (list.items.filter { !promotedIds.contains($0.id) } + promoted).sorted { $0.index < $1.index }
        return EngineChatList(items: items, groupItems: list.groupItems, additionalItems: list.additionalItems, hasEarlier: list.hasEarlier, hasLater: list.hasLater, isLoading: list.isLoading)
    }
}

private extension EngineChatList.Item {
    func withLocalPinIndex(_ index: ChatListIndex) -> EngineChatList.Item {
        EngineChatList.Item(
            id: id, index: .chatList(index), messages: messages, readCounters: readCounters, isMuted: isMuted,
            draft: draft, threadData: threadData, renderedPeer: renderedPeer, presence: presence,
            hasUnseenMentions: hasUnseenMentions, hasUnseenReactions: hasUnseenReactions, hasUnseenPollVotes: hasUnseenPollVotes,
            forumTopicData: forumTopicData, topForumTopicItems: topForumTopicItems, hasFailed: hasFailed, isContact: isContact,
            autoremoveTimeout: autoremoveTimeout, storyStats: storyStats, displayAsTopicList: displayAsTopicList,
            isPremiumRequiredToMessage: isPremiumRequiredToMessage, mediaDraftContentType: mediaDraftContentType, isSpam: isSpam
        )
    }
}
