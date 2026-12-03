import Foundation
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
    case roundVideoCountdown
    case roundVideoRecordAt60FPS
    case roundVideoMaximumQuality
    case downloadTikTok
    case downloadYouTubeShorts
    case downloadInstagramReels
    case signDownloadedMedia

    private var key: String { "ForkMediaPreference." + rawValue }

    public var isEnabled: Bool {
        get { self == .localPremium ? ForkLocalPremiumPreference.isEnabled : UserDefaults.standard.bool(forKey: key) }
        nonmutating set {
            if self == .localPremium {
                ForkLocalPremiumPreference.isEnabled = newValue
                return
            }
            UserDefaults.standard.set(newValue, forKey: key)
            Self.apply()
        }
    }

    public static func apply() {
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
