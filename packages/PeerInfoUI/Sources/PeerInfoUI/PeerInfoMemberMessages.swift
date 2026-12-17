import AppAnalytics
import ChatModeTypes
import ChatHistoryModel
import Foundation
import HiddenChatHooks
import InputDataUI
import LoomCore
import LoomTelegram
import LoomUI
import MessageTextUtils
import Postbox
import SwiftSignalKit
import TGUIKit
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
        groupsDisposable.set((groups.state |> deliverOnMainQueue).start(next: { [weak self] value in
            guard let self, self.groupPeers == nil, case let .ready(canLoadMore) = value.dataState else { return }
            if canLoadMore {
                self.groups.loadMore()
                return
            }
            let visibility = FeatureHiddenChatsHooks.context(for: context.account).current
            let peers = value.peers.compactMap { $0.peer }.filter { visibility.isVisible($0.id) }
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
                let description = message.text.isEmpty ? chatListText(account: self.context.account, for: message._asMessage(), isPremium: self.context.isPremium).string : message.text
                let preview = description.isEmpty ? L.peerInfo.memberMessagesMedia : String(description.prefix(300))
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

enum PeerInfoMemberMessages {
    static func open(context: any AccountContextProtocol, userId: PeerId, navigation: NavigationViewController?, analyticsContext: AnalyticsContext) {
        guard let environment = (context as? LoomUIContextProviding)?.loomUI else { return }
        let search = PeerInfoMemberMessagesSearch(context: context, userId: userId)
        let libraries = LoomLibraries([LoomTelegramLibraries.memberMessages])
        libraries.implementSource("memberMessages.state") { _, _, update in
            let visibility = FeatureHiddenChatsHooks.context(for: context.account).visibility
            let disposable = (combineLatest(search.updates, visibility) |> deliverOnMainQueue).start(next: { state, visibility in
                let visibleRows = state.messages.filter { row in
                    guard let target = search.message(id: row.key) else { return false }
                    return visibility.isVisible(target.id.peerId)
                }
                let status: String
                if state.floodWait {
                    status = L.peerInfo.memberMessagesRateLimited
                } else if state.groupCount == nil {
                    status = L.peerInfo.memberMessagesLoading
                } else if !state.finished {
                    status = "\(L.peerInfo.memberMessagesSearching) \(state.searched + 1)/\(state.groupCount ?? 0)"
                } else if visibleRows.isEmpty {
                    status = L.peerInfo.memberMessagesEmpty
                } else {
                    status = "\(L.peerInfo.memberMessagesFound) \(visibleRows.count) · \(state.groupCount ?? 0)"
                }
                update(.record([
                    "ready": .bool(true),
                    "status": .string(status),
                    "rows": .list(visibleRows.map { row in
                        let date = DateFormatter.localizedString(from: Date(timeIntervalSince1970: TimeInterval(row.timestamp)), dateStyle: .medium, timeStyle: .short)
                        return .record(["id": .string(row.key), "title": .string("\(row.group) · \(date)"), "text": .string(row.text)])
                    }),
                ]))
            })
            return { disposable.dispose() }
        }
        libraries.implementAction("memberMessages.open") { args, _ in
            guard let id = args.first?.asString, let target = search.message(id: id),
                  FeatureHiddenChatsHooks.context(for: context.account).current.isVisible(target.id.peerId) else { return }
            if target.flags.contains(.isForum), let threadId = target.threadId {
                _ = AppActions.perform(.peerInfoOpenMemberTopic, context, (threadId, target.id))?.startStandalone()
            } else {
                let location: ChatLocation
                if target.flags.contains(.isMonoforum), let threadId = target.threadId {
                    location = .makeSaved(target.id.peerId, threadId: threadId, isMonoforum: true)
                } else {
                    location = .peer(target.id.peerId)
                }
                PeerInfoAppActions.navigateToChatObserved(navigation, context, location, .history, ChatFocusTarget(messageId: target.id), nil, analyticsContext: analyticsContext)
            }
        }
        guard let controller = LoomScreens.make(.bundled(id: "peer.member_messages", bundle: .module), environment: environment,
                                                account: context, libraries: libraries) else { return }
        navigation?.push(controller)
    }
}
