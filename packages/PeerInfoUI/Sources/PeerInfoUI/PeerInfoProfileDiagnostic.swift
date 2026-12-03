import Cocoa
import InAppSettings
import Postbox
import TelegramContext
import TelegramCore
import TelegramTheme

enum PeerInfoProfileDiagnostic: Equatable {
    case mutualContact(Bool)
    case creationDate(Int32)
    case photoDatacenter(Int)
    case joinDate(Int32)
    case registrationDate(String)

    var stableIndex: Int {
        switch self {
        case .mutualContact: return 0
        case .creationDate: return 1
        case .photoDatacenter: return 2
        case .joinDate: return 3
        case .registrationDate: return 4
        }
    }

    static func values(for peer: Peer, cachedData: CachedPeerData?, accountPeerID: PeerId) -> [Self] {
        var values: [Self] = []
        if FastSettings.showMutualContact, let user = peer as? TelegramUser, user.id != accountPeerID, user.botInfo == nil {
            values.append(.mutualContact(user.flags.contains(.mutualContact)))
        }
        if FastSettings.showChatCreationDate {
            let timestamp: Int32
            if let group = peer as? TelegramGroup {
                timestamp = group.creationDate
            } else if let channel = peer as? TelegramChannel, channel.participationStatus != .member {
                timestamp = channel.creationDate
            } else {
                timestamp = 0
            }
            if timestamp > 0 {
                values.append(.creationDate(timestamp))
            }
        }
        if FastSettings.showProfilePhotoDatacenter, let resource = peer.smallProfileImage?.resource as? CloudPeerPhotoSizeMediaResource,
           resource.datacenterId > 0 {
            values.append(.photoDatacenter(resource.datacenterId))
        }
        if ForkChatDiagnosticPreference.showGroupJoinDate.isEnabled,
           let timestamp = joinDate(for: peer, cachedData: cachedData, accountPeerID: accountPeerID), timestamp > 0 {
            values.append(.joinDate(timestamp))
        }
        if FastSettings.showProfilePhotoDatacenter, let registration = (cachedData as? CachedUserData)?.peerStatusSettings?.registrationDate,
           !registration.isEmpty {
            values.append(.registrationDate(registration))
        }
        return values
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

    func item<Context: AccountContextProtocol>(_ size: NSSize, stableId: AnyHashable, viewType: PeerInfoViewType, arguments: PeerInfoArguments<Context>) -> TextAndLabelItem {
        func date(_ timestamp: Int32) -> String {
            let formatter = DateFormatter()
            formatter.locale = appAppearance.locale
            formatter.dateStyle = .medium
            return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(timestamp)))
        }
        let label: String
        let value: String
        let canCopy: Bool
        switch self {
        case let .mutualContact(isMutual):
            label = L.peerInfo.diagnosticsMutualContact
            value = isMutual ? L.peerInfo.diagnosticsYes : L.peerInfo.diagnosticsNo
            canCopy = false
        case let .creationDate(timestamp):
            label = L.peerInfo.diagnosticsCreated
            value = date(timestamp)
            canCopy = true
        case let .joinDate(timestamp):
            label = L.peerInfo.diagnosticsJoined
            value = date(timestamp)
            canCopy = true
        case let .photoDatacenter(id):
            label = L.peerInfo.diagnosticsPhotoDatacenter
            value = String(id)
            canCopy = true
        case let .registrationDate(registration):
            label = L.peerInfo.diagnosticsRegistered
            value = registration
            canCopy = true
        }
        return TextAndLabelItem(size, stableId: stableId, label: label, copyMenuText: L.text.copyText, text: value, context: arguments.context, viewType: viewType, profileStyle: true, canCopy: canCopy, _copyToClipboard: {
            arguments.copy(value)
        })
    }
}
