import AppAnalytics
import ChatModeTypes
import ChatHistoryModel
import Foundation
import HiddenChats
import InputDataUI
import LoomCore
import LoomTelegram
import LoomUI
import Postbox
import SwiftSignalKit
import TelegramContext
import TelegramCore
import TelegramUtils

public extension AppAction where Input == (Int64, MessageId), Output == Signal<Bool, NoError> {
    static var peerInfoOpenMemberTopic: Self { .init("peerInfo.openMemberTopic") }
}

private final class PeerInfoMemberMessagesSearch {
    private let context: any AccountContextProtocol
    private let userId: PeerId
    private let groups: GroupsInCommonContext
    private let groupsDisposable = MetaDisposable()
    private let searchDisposable = MetaDisposable()
    private let promise = ValuePromise(MemberMessageSearchState(), ignoreRepeated: true)
    private var state = MemberMessageSearchState()
    private var groupPeers: [Peer]?
    private var messageIds: [String: (id: MessageId, threadId: Int64?, flags: TelegramChannelFlags)] = [:]

    init(context: any AccountContextProtocol, userId: PeerId) {
        self.context = context
        self.userId = userId
        self.groups = GroupsInCommonContext(account: context.account, peerId: userId)
        let visibility = HiddenChatsContext.context(for: context.account).visibilityWhenLoaded
        groupsDisposable.set(combineLatest(queue: .mainQueue(), groups.state, visibility).start(next: { [weak self] value, visibility in
            guard let self, self.groupPeers == nil, case let .ready(canLoadMore) = value.dataState else { return }
            if canLoadMore {
                self.groups.loadMore()
                return
            }
            let peers = value.peers.compactMap(\.chatMainPeer).filter { visibility.isVisible($0.id) }
            self.groupPeers = peers
            self.state.setGroups(peers.count)
            self.promise.set(self.state)
            self.search(index: 0)
        }))
    }

    deinit {
        groupsDisposable.dispose()
        searchDisposable.dispose()
    }

    var updates: Signal<MemberMessageSearchState, NoError> { promise.get() }

    func message(id: String) -> (id: MessageId, threadId: Int64?, flags: TelegramChannelFlags)? { messageIds[id] }

    private func search(index: Int) {
        guard let groupPeers, index < groupPeers.count else { return }
        let group = groupPeers[index]
        searchDisposable.set((context.engine.messages.bananaMessages(from: userId, in: group.id, limit: 30)
        |> deliverOnMainQueue).start(next: { [weak self] messages in
            guard let self else { return }
            let rows = messages.map { message -> MemberMessageSearchState.Row in
                let key = "\(message.id.peerId.toInt64()):\(message.id.namespace):\(message.id.id)"
                self.messageIds[key] = (message.id, message.threadId, (group as? TelegramChannel)?.flags ?? [])
                let description = message.text.isEmpty ? (pullText(from: message._asMessage()).string as String) : message.text
                let preview = String(description.prefix(300))
                return .init(key: key, group: group.displayTitle, timestamp: message.timestamp, messageId: message.id.id, text: preview)
            }
            self.state.append(rows)
            self.promise.set(self.state)
            self.continueAfterDelay(index: index + 1)
        }, error: { [weak self] error in
            guard let self else { return }
            switch error {
            case .floodWait:
                self.state.stopOnFloodWait()
                self.promise.set(self.state)
            case .generic:
                self.state.append([])
                self.promise.set(self.state)
                self.continueAfterDelay(index: index + 1)
            }
        }))
    }

    private func continueAfterDelay(index: Int) {
        guard !state.finished else { return }
        searchDisposable.set((Signal<Never, NoError>.complete()
        |> delay(Double.random(in: 0.4...0.8), queue: Queue.mainQueue())).start(completed: { [weak self] in
            self?.search(index: index)
        }))
    }
}

final class MemberMessagesLoomLibrary: LoomBoundLibrary {
    private let context: any AccountContextProtocol
    private let search: PeerInfoMemberMessagesSearch
    private let origin: AnalyticsContext

    init?(_ arguments: LoomScreenArguments) {
        guard let context = arguments.context, let id = arguments.peer() else { return nil }
        self.context = context
        self.origin = arguments.native("analyticsContext") ?? Analytics.shared.unresolvedContext()
        self.search = PeerInfoMemberMessagesSearch(context: context, userId: id)
    }

    func bind(_ screen: inout LoomScreenConfiguration) {
        let libraries = LoomLibraries([LoomTelegramLibraries.memberMessages])
        let hidden = HiddenChatsContext.context(for: context.account)
        libraries.bindSource("memberMessages.state") { [search] (emit: LoomEmit) in
            emit.observe(combineLatest(search.updates, hidden.visibilityWhenLoaded)) { state, visibility -> Value in
                let rows = state.messages.compactMap { row -> Value? in
                    guard let target = search.message(id: row.key), visibility.isVisible(target.id.peerId) else { return nil }
                    return ["id": .string(row.key), "group": .string(row.group), "time": .int(Int(row.timestamp)), "text": .string(row.text)]
                }
                return ["ready": true, "floodWait": .bool(state.floodWait), "finished": .bool(state.finished),
                        "searched": .int(state.searched), "groups": state.groupCount.map(Value.int) ?? .null, "rows": .list(rows)]
            }
        }
        libraries.bindAction("memberMessages.open") { [search, context, origin] (id: String, call: LoomCall) in
            guard let target = search.message(id: id), hidden.currentIfLoaded?.isVisible(target.id.peerId) == true else { return }
            if target.flags.contains(.isForum), let threadId = target.threadId {
                _ = AppActions.perform(.peerInfoOpenMemberTopic, context, (threadId, target.id))?.startStandalone()
            } else {
                let location: ChatLocation
                if target.flags.contains(.isMonoforum), let threadId = target.threadId {
                    location = .makeSaved(target.id.peerId, threadId: threadId, isMonoforum: true)
                } else {
                    location = .peer(target.id.peerId)
                }
                PeerInfoAppActions.navigateToChatObserved(call.ownerScreen?.navigationController, context, location, .history, ChatFocusTarget(messageId: target.id), nil, analyticsContext: origin)
            }
        }
        screen.libraries = libraries
    }
}
