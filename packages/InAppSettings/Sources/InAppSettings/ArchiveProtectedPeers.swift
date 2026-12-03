import Postbox
import SwiftSignalKit
import TelegramCore

public func archiveProtectedPeerIds(account: Account, session: ArchiveLockSession) -> Signal<Set<PeerId>, NoError> {
    return session.changes
    |> map { $0.status(account.id) != .disabled }
    |> distinctUntilChanged
    |> mapToSignal { configured -> Signal<Set<PeerId>, NoError> in
        guard configured else { return .single([]) }
        return TelegramEngine(account: account).messages.chatList(group: .archive, count: 100)
        |> mapToSignal { _ in
            account.postbox.transaction { Set($0.chatListGetAllPeerIds(groupId: Namespaces.PeerGroup.archive)) }
        }
    }
    |> distinctUntilChanged
}
