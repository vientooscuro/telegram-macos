import Foundation
import PlatformServices
import TelegramCore

public enum ForkMediaPreference: String, CaseIterable {
    case parallelDownloads
    case accelerateUpload
    case downloadSpeedBoost
    case removeLinkPreviews
    case fixLinkPreviews
    case infiniteRecentStickers
    case keepStickerCache
    case localPremium
    case bypassDownloadRestrictions
    case roundVideoCountdown
    case roundVideoRecordAt60FPS
    case roundVideoMaximumQuality
    case roundVideoFocusOnTap
    case roundVideoRemembersCamera
    case roundVideoStartsWithRear
    case staticRoundVideoZoom
    case roundVideoAlwaysResetZoom
    case downloadTikTok
    case downloadYouTubeShorts
    case downloadInstagramReels
    case signDownloadedMedia

    private var key: String { "ForkMediaPreference." + rawValue }

    public var isEnabled: Bool {
        get {
            switch self {
            case .localPremium: return ForkLocalPremiumPreference.isEnabled
            case .bypassDownloadRestrictions: return ForkBypassPreference.isEnabled
            default: return UserDefaults.settings.bool(forKey: key)
            }
        }
        nonmutating set {
            if self == .localPremium {
                ForkLocalPremiumPreference.isEnabled = newValue
                return
            }
            if self == .bypassDownloadRestrictions {
                ForkBypassPreference.isEnabled = newValue
                return
            }
            UserDefaults.settings.set(newValue, forKey: key)
            Self.apply()
        }
    }

    public static func apply() {
        ForkBypassPreference.apply()
        ForkDeletedReplyQuote.enabled = ForkChatDiagnosticPreference.quoteRepliesToDeleted.isEnabled
        ForkKeepStickerCacheSettings.enabled = Self.keepStickerCache.isEnabled
        ForkKeepBannedChatsSettings.enabled = ForkChatDiagnosticPreference.keepBannedChats.isEnabled
        var state = ForkExtrasHotFlags.current
        state.removePings = ForkChatDiagnosticPreference.removePings.isEnabled
        state.pollResultsBeforeVoting = ForkChatDiagnosticPreference.pollResultsBeforeVoting.isEnabled
        state.hidePaidReactions = ForkChatDiagnosticPreference.hidePaidReactions.isEnabled
        state.hideReactionsBar = ForkChatDiagnosticPreference.hideReactionsBar.isEnabled
        state.useRecentEmojiInReactions = ForkChatDiagnosticPreference.useRecentEmojiInReactions.isEnabled
        state.hidePremiumStatuses = ForkChatDiagnosticPreference.hidePremiumStatuses.isEnabled
        state.hideVerification = ForkChatDiagnosticPreference.hideVerification.isEnabled
        state.parallelDownloads = Self.parallelDownloads.isEnabled
        state.accelerateUpload = Self.accelerateUpload.isEnabled
        state.downloadSpeedBoost = Self.downloadSpeedBoost.isEnabled
        state.removeLinkPreviews = Self.removeLinkPreviews.isEnabled
        state.infiniteRecentStickers = Self.infiniteRecentStickers.isEnabled
        ForkExtrasHotFlags.update(state)
    }
}
