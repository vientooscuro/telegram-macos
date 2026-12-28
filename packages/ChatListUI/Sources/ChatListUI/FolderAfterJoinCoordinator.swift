import HiddenChats
import InAppSettings
import InputDataUI
import LoomCore
import Postbox
import SwiftSignalKit
import TelegramContext
import TelegramCore

public enum FolderAfterJoinCoordinator {
    private struct Join: Hashable {
        let account: AccountRecordId
        let peer: PeerId
    }

    private static var pending: [Join: MetaDisposable] = [:]

    public static func observe(context: any AccountContextProtocol, peerId: PeerId) {
        guard canOffer(context: context, peerId: peerId) else { return }
        let join = Join(account: context.account.id, peer: peerId)
        guard pending[join] == nil else { return }

        let disposable = MetaDisposable()
        pending[join] = disposable
        let membership = context.engine.data.subscribe(TelegramEngine.EngineData.Item.Peer.Peer(id: peerId))
        let ready = combineLatest(membership, context.sharedContext.activeAccounts, FastSettings.chooseFolderAfterJoinChanged)
        |> deliverOnMainQueue
        |> map { [weak context] peer, accounts, enabled -> Bool? in
            guard context != nil, enabled, accounts.accounts.contains(where: { $0.0 == join.account }) else { return false }
            guard accounts.primary?.id == join.account, isMember(peer) else { return nil }
            return true
        }
        |> filter { $0 != nil }
        |> take(1)
        disposable.set(ready.start(next: { [weak context] ready in
            pending.removeValue(forKey: join)?.dispose()
            if ready == true, let context {
                offer(context: context, peerId: peerId)
            }
        }))
    }

    private static func canOffer(context: any AccountContextProtocol, peerId: PeerId) -> Bool {
        guard FastSettings.chooseFolderAfterJoin, context.isCurrent, !context.isFrozen, !context.isExternal, !context.isSupport,
              let visibility = HiddenChatsContext.context(for: context.account).currentIfLoaded else { return false }
        return visibility.isVisible(peerId)
    }

    private static func isMember(_ peer: EnginePeer?) -> Bool {
        switch peer {
        case let .channel(channel): return channel.participationStatus == .member
        case let .legacyGroup(group): return group.membership == .Member
        default: return false
        }
    }

    private static func canInclude(_ peerId: PeerId, in folder: ChatListFilterData, limit: Int) -> Bool {
        return folder.includePeers.peers.count < limit
            && !folder.includePeers.peers.contains(peerId)
            && !folder.includePeers.pinnedPeers.contains(peerId)
    }

    private static func folderLimit(context: any AccountContextProtocol) -> Signal<Int, NoError> {
        context.engine.data.get(
            TelegramEngine.EngineData.Item.Peer.Peer(id: context.peerId),
            TelegramEngine.EngineData.Item.Configuration.UserLimits(isPremium: false),
            TelegramEngine.EngineData.Item.Configuration.UserLimits(isPremium: true)
        ) |> map { peer, standard, premium in
            Int((peer?.isPremium == true ? premium : standard).maxFolderChatsCount)
        }
    }

    private static func offer(context: any AccountContextProtocol, peerId: PeerId) {
        let snapshot = combineLatest(context.engine.peers.currentChatListFilters(), folderLimit(context: context))
        |> take(1)
        |> deliverOnMainQueue
        _ = snapshot.startStandalone(next: { [weak context] filters, limit in
            guard let context, canOffer(context: context, peerId: peerId) else { return }
            let folders: [Value] = filters.compactMap { filter in
                guard case let .filter(id, title, _, data) = filter, canInclude(peerId, in: data, limit: limit) else { return nil }
                return .record(["id": .string(String(id)), "title": .string(title.text)])
            }
            guard !folders.isEmpty else { return }
            LoomScreens.open("chatlist.folder_after_join", context: context, state: ["folders": .list(folders)], presentation: .modal, onResult: { [weak context] value in
                guard let context, let selected = value.asString, let folderId = Int32(selected) else { return }
                add(peerId: peerId, to: folderId, context: context)
            })
        })
    }

    private static func add(peerId: PeerId, to folderId: Int32, context: any AccountContextProtocol) {
        let membership = context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: peerId))
        let snapshot = combineLatest(membership, folderLimit(context: context)) |> take(1) |> deliverOnMainQueue
        _ = snapshot.startStandalone(next: { [weak context] peer, limit in
            guard let context, canOffer(context: context, peerId: peerId), isMember(peer) else { return }
            _ = context.engine.peers.updateChatListFiltersInteractively { filters in
                guard FastSettings.chooseFolderAfterJoin else { return filters }
                return filters.map { filter in
                    guard case let .filter(id, title, emoticon, data) = filter, id == folderId,
                          canInclude(peerId, in: data, limit: limit) else { return filter }
                    var updated = data
                    guard updated.addIncludePeer(peerId: peerId) else { return filter }
                    return .filter(id: id, title: title, emoticon: emoticon, data: updated)
                }
            }.startStandalone()
        })
    }
}
