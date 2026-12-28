import InAppSettings
import LoomCore
import Postbox
import TelegramCore

enum PeerInfoProfileDiagnostic {
    static func facts(peer: Peer?, view: PeerView, account: PeerId) -> Value {
        guard let peer, view.peerId.namespace != Namespaces.Peer.SecretChat else { return .null }
        var result: LoomRecord = [:]
        if FastSettings.showMutualContact, let user = peer as? TelegramUser, user.id != account, user.botInfo == nil {
            result["mutualContact"] = .bool(user.flags.contains(.mutualContact))
        }
        if FastSettings.showChatCreationDate {
            if let group = peer as? TelegramGroup, group.creationDate > 0 {
                result["created"] = .int(Int(group.creationDate))
            } else if let channel = peer as? TelegramChannel, channel.participationStatus != .member, channel.creationDate > 0 {
                result["created"] = .int(Int(channel.creationDate))
            }
        }
        if FastSettings.showProfilePhotoDatacenter {
            if let resource = peer.smallProfileImage?.resource as? CloudPeerPhotoSizeMediaResource, resource.datacenterId > 0 {
                result["photoDc"] = .int(Int(resource.datacenterId))
            }
            if let date = (view.cachedData as? CachedUserData)?.peerStatusSettings?.registrationDate, !date.isEmpty { result["registered"] = .string(date) }
        }
        if ForkChatDiagnosticPreference.showGroupJoinDate.isEnabled,
           let timestamp = joinDate(for: peer, cachedData: view.cachedData, accountPeerID: account), timestamp > 0 {
            result["joined"] = .int(Int(timestamp))
        }
        return .record(result)
    }

    static func joinDate(for peer: Peer, cachedData: CachedPeerData?, accountPeerID: PeerId) -> Int32? {
        if let channel = peer as? TelegramChannel, channel.participationStatus == .member, !channel.isMonoForum {
            return channel.creationDate
        }
        guard let group = peer as? TelegramGroup, group.membership == .Member,
              let participant = (cachedData as? CachedGroupData)?.participants?.participants.first(where: { $0.peerId == accountPeerID }) else { return nil }
        switch participant {
        case let .member(_, _, invitedAt, _), let .admin(_, _, invitedAt, _): return invitedAt
        case .creator: return group.creationDate
        }
    }
}
