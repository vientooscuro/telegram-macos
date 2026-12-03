import Postbox
import TelegramCore

public enum PeerIdentityBadgePresentation {
    public static func peer(_ peer: Peer, accountPeerId: PeerId, policy: IdentityBadgePolicy = ForkExtrasHotFlags.current.identityBadgePolicy) -> Peer {
        let hidesStatus = policy.hidesPremiumStatus(isOwnPeer: peer.id == accountPeerId)
        let hidesVerification = !policy.showsVerification
        guard (hidesStatus && (peer.isPremium || peer.emojiStatus != nil))
            || (hidesVerification && (peer.isVerified || peer.verificationIconFileId != nil)) else { return peer }

        if let user = peer as? TelegramUser {
            var flags = user.flags
            if hidesStatus { flags.remove(.isPremium) }
            if hidesVerification { flags.remove(.isVerified) }
            return TelegramUser(id: user.id, accessHash: user.accessHash, firstName: user.firstName, lastName: user.lastName,
                                username: user.username, phone: user.phone, photo: user.photo, botInfo: user.botInfo,
                                restrictionInfo: user.restrictionInfo, flags: flags, emojiStatus: hidesStatus ? nil : user.emojiStatus,
                                usernames: user.usernames, storiesHidden: user.storiesHidden, nameColor: user.nameColor,
                                backgroundEmojiId: user.backgroundEmojiId, profileColor: user.profileColor,
                                profileBackgroundEmojiId: user.profileBackgroundEmojiId, subscriberCount: user.subscriberCount,
                                verificationIconFileId: hidesVerification ? nil : user.verificationIconFileId, linkedCommunityId: user.linkedCommunityId)
        }
        if let channel = peer as? TelegramChannel {
            var flags = channel.flags
            if hidesVerification { flags.remove(.isVerified) }
            var projected = flags == channel.flags ? channel : channel.withUpdatedFlags(flags)
            if hidesStatus, projected.emojiStatus != nil { projected = projected.withUpdatedEmojiStatus(nil) }
            if hidesVerification, projected.verificationIconFileId != nil { projected = projected.withUpdatedVerificationIconFileId(nil) }
            return projected
        }
        return peer
    }
}
