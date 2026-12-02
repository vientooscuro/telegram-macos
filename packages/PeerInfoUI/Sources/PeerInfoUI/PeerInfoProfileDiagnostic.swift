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

    var stableIndex: Int {
        switch self {
        case .mutualContact: return 0
        case .creationDate: return 1
        case .photoDatacenter: return 2
        }
    }

    static func values(for peer: Peer, accountPeerID: PeerId) -> [Self] {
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
        return values
    }

    func item<Context: AccountContextProtocol>(_ size: NSSize, stableId: AnyHashable, viewType: PeerInfoViewType, arguments: PeerInfoArguments<Context>) -> TextAndLabelItem {
        let label: String
        let value: String
        let canCopy: Bool
        switch self {
        case let .mutualContact(isMutual):
            label = L.peerInfo.diagnosticsMutualContact
            value = isMutual ? L.peerInfo.diagnosticsYes : L.peerInfo.diagnosticsNo
            canCopy = false
        case let .creationDate(timestamp):
            let formatter = DateFormatter()
            formatter.locale = appAppearance.locale
            formatter.dateStyle = .medium
            label = L.peerInfo.diagnosticsCreated
            value = formatter.string(from: Date(timeIntervalSince1970: TimeInterval(timestamp)))
            canCopy = true
        case let .photoDatacenter(id):
            label = L.peerInfo.diagnosticsPhotoDatacenter
            value = String(id)
            canCopy = true
        }
        return TextAndLabelItem(size, stableId: stableId, label: label, copyMenuText: L.text.copyText, text: value, context: arguments.context, viewType: viewType, profileStyle: true, canCopy: canCopy, _copyToClipboard: {
            arguments.copy(value)
        })
    }
}
