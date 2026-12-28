import Foundation
import PlatformServices
import SwiftSignalKit

public enum ForkChatDiagnosticPreference: String, CaseIterable {
    case showMessageSeconds
    case showMessageId
    case showGroupJoinDate
    case showHiddenAdminBadges
    case exactCounts
    case saveMyDeletedMessages
    case hideViaBot
    case hideBotAutomation
    case hideBirthdayNotifications
    case channelBottomDiscuss
    case expireTtlButton
    case hidePaidReactions
    case hideReactionsBar
    case hideChannelPostReactions
    case confirmReactionsInUnjoinedChats
    case stayAtLatestMessageAfterRefresh
    case useRecentEmojiInReactions
    case showChannelForwardCount
    case hideEmptyReplyDrafts
    case hideFolderUnreadCount
    case compactFolderNames
    case hideAllChats
    case hideArchive
    case wideChannelPosts
    case rememberLastFolder
    case hideShareButton
    case hideGiftButton
    case hideChannelBottomButton
    case hideRichTextEditor
    case hideGreetingSticker
    case mentionAvatars
    case avatarLongPressMention
    case commaAfterMention
    case hidePremiumStatuses
    case hideVerification
    case hidePrivateChatActivities
    case hideBlockedMessages
    case hidePhoneNumberInChatTitle
    case keepBannedChats
    case hashtagsPreferCurrentChat
    case hidePinnedNotifications
    case hideMentionNotifications
    case disableStoryCreation
    case confirmBeforeCall
    case removePings
    case showMessagesFromMember
    case confirmChatPreviewEntry
    case exactLastSeen
    case relativeLastSeen
    case showsOfflineDot
    case saveMedia
    case proactiveSaveMedia
    case quoteRepliesToDeleted
    case pollResultsBeforeVoting
    case appleVoiceTranscription
    case disableProfileMusicAutoplay
    case onlyAddedStickers
    case hideStickerReplyColors
    case hideStickerReplyEmoji
    case hideStickerReplyBackground
    case hidePremiumReplyEmoji
    case disableColoredReplies
    case disableCustomBackgrounds
    case hideStickerStatus
    case hideStickerChecks
    case autoRevealSpoilers

    private static let enabledPreferences = ValuePromise(Set(ForkChatDiagnosticPreference.allCases.filter(\.isEnabled)), ignoreRepeated: true)

    private var key: String { "ForkChatDiagnosticPreference." + rawValue }

    public var isEnabled: Bool {
        get { (UserDefaults.settings.object(forKey: key) as? Bool) ?? (self == .saveMedia || self == .keepBannedChats || self == .useRecentEmojiInReactions || self == .expireTtlButton) }
        nonmutating set {
            UserDefaults.settings.set(newValue, forKey: key)
            if self == .hideReactionsBar || self == .useRecentEmojiInReactions || self == .hidePaidReactions || self == .hidePremiumStatuses || self == .hideVerification || self == .keepBannedChats || self == .quoteRepliesToDeleted || self == .pollResultsBeforeVoting || self == .removePings {
                ForkMediaPreference.apply()
            }
            Self.enabledPreferences.set(Set(Self.allCases.filter(\.isEnabled)))
        }
    }

    public static var changed: Signal<Set<Self>, NoError> { enabledPreferences.get() }

    public static func count<T: BinaryInteger>(_ value: T, abbreviated: @autoclosure () -> String) -> String {
        guard exactCounts.isEnabled else { return abbreviated() }
        var reversed = ""
        for (index, digit) in String(value.magnitude).reversed().enumerated() {
            if index != 0 && index.isMultiple(of: 3) { reversed.append("\u{2009}") }
            reversed.append(digit)
        }
        return (value < 0 ? "-" : "") + String(reversed.reversed())
    }
}
