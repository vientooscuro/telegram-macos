import Foundation

enum PeerInfoMemberMessagesPolicy {
    static func actions(enabled: Bool, isSelf: Bool, hasSourceGroup: Bool, commonGroupCount: Int32) -> (here: Bool, common: Bool) {
        guard enabled, !isSelf else { return (false, false) }
        return (hasSourceGroup, commonGroupCount > 0)
    }
}
