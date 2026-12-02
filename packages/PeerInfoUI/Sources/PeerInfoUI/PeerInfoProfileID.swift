import InAppSettings
import Postbox
import TelegramCore

enum PeerInfoProfileID {
    static func text(_ peerId: PeerId, botAPI: Bool = FastSettings.useBotAPIProfileIDs) -> String {
        let rawID = peerId.id._internalGetInt64Value()
        guard botAPI, rawID >= 0 else {
            return String(rawID)
        }
        switch peerId.namespace {
        case Namespaces.Peer.CloudGroup:
            return String(-rawID)
        case Namespaces.Peer.CloudChannel:
            let (id, overflow) = Int64(-1_000_000_000_000).subtractingReportingOverflow(rawID)
            return String(overflow ? rawID : id)
        default:
            return String(rawID)
        }
    }
}
