import InputDataUI
import HiddenChats

import Postbox
import SwiftSignalKit
import TelegramContext
import TelegramCore

func confirmReadAllChats(context: any AccountContextProtocol, onServer: Bool) {
    guard !HiddenChatsContext.context(for: context.account).isPrivate else { return }
    LoomAppUI.ask(onServer ? L.chatList.readAllServerInfo : L.chatList.readAllDeviceInfo, title: L.chatList.readAllChats,
                  ok: onServer ? L.chatList.readAllOnServer : L.chatList.readAllOnDevice,
                  option: L.chatList.readAllIncludeArchive, for: context.window) { answer in
        if answer.ok { readAllChats(context: context, includeArchived: answer.checked, onServer: onServer) }
    }
}

private func readAllChats(context: any AccountContextProtocol, includeArchived: Bool, onServer: Bool) {
    let engine = context.engine
    let hiddenChats = HiddenChatsContext.context(for: context.account)
    let signal = engine.messages.bananaReadAllChatPeerIds(includeArchived: includeArchived, onServer: onServer)
    |> mapToSignal { ids -> Signal<String, NoError> in
        let visibility = hiddenChats.current
        guard !visibility.isPrivate else { return .complete() }
        let peers = ids.filter { visibility.isVisible($0) }
        guard !peers.isEmpty else { return .single(L.chatList.readAllEmpty) }
        if !onServer {
            return engine.messages.bananaReadChatsOnThisDevice(peerIds: peers)
            |> map { L.chatList.readAllDeviceResult($0, peers.count) }
        }
        let sentCount = Atomic(value: 0)
        let batchSize = 20
        var updates: Signal<Never, NoError> = .complete()
        for start in stride(from: 0, to: peers.count, by: batchSize) {
            let batch = Array(peers[start ..< min(start + batchSize, peers.count)])
            let read = Signal<Never, NoError> { subscriber in
                let current = hiddenChats.current
                let visible = current.isPrivate ? [] : batch.filter { current.isVisible($0) }
                guard !visible.isEmpty else {
                    subscriber.putCompletion()
                    return EmptyDisposable
                }
                return engine.messages.togglePeersUnreadMarkInteractively(peerIds: visible, setToValue: false).start(completed: {
                    _ = sentCount.modify { $0 + visible.count }
                    subscriber.putCompletion()
                })
            }
            updates = updates |> then(start == 0 ? read : read |> delay(1.0, queue: Queue.concurrentDefaultQueue()))
        }
        return updates |> map { _ -> String in } |> then(Signal { subscriber in
            subscriber.putNext(L.chatList.readAllServerResult(sentCount.with { $0 }))
            subscriber.putCompletion()
            return EmptyDisposable
        })
    }
    |> deliverOnMainQueue
    _ = signal.startStandalone(next: { text in
        guard !hiddenChats.current.isPrivate else { return }
        LoomAppUI.info(text, title: L.chatList.readAllChats, for: context.window)
    })
}
