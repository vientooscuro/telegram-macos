import Postbox
import TelegramCore

public enum PinnedMessageNotificationVisibility {
    public static func suppresses(media: [Media], isReaction: Bool, hidesPinned: Bool = ForkChatDiagnosticPreference.hidePinnedNotifications.isEnabled) -> Bool {
        guard hidesPinned, !isReaction else { return false }
        return media.contains {
            guard let action = $0 as? TelegramMediaAction, case .pinnedMessageUpdated = action.action else { return false }
            return true
        }
    }
}
