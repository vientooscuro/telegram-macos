import Foundation
import PlatformServices
import TelegramCore

public enum GhostModeOption: String, CaseIterable {
    case reads
    case stories
    case online
    case typing
    case autoOffline
    case readOnInteract
    case askBeforeStory

    private var engineKey: WritableKeyPath<ForkGhostModeSettings.State, Bool>? {
        switch self {
        case .reads: return \.suppressMessageReads
        case .stories: return \.suppressStoryViews
        case .online: return \.suppressOnline
        case .typing: return \.suppressOutgoingActivity
        case .autoOffline: return \.goOfflineAutomatically
        case .readOnInteract: return \.readOnInteract
        case .askBeforeStory: return nil
        }
    }

    public func isEnabled(in state: ForkGhostModeSettings.State) -> Bool {
        return engineKey.map { state[keyPath: $0] } ?? false
    }

    public func changing(_ enabled: Bool, in state: ForkGhostModeSettings.State) -> ForkGhostModeSettings.State {
        guard let engineKey else { return state }
        var updated = state
        updated[keyPath: engineKey] = enabled
        return updated
    }
}

public enum GhostModePreferences {
    private static let storyPromptKey = "ForkGhostModePreferences.askBeforeStory.v1"

    public static var asksBeforeOpeningStory: Bool {
        return UserDefaults.settings.bool(forKey: storyPromptKey)
    }

    public static func set(_ enabled: Bool, for option: GhostModeOption) {
        if option == .askBeforeStory {
            UserDefaults.settings.set(enabled, forKey: storyPromptKey)
            return
        }
        let state = option.changing(enabled, in: ForkGhostModeSettings.current)
        ForkGhostModeSettings.applyPreferences(
            suppressOutgoingActivity: state.suppressOutgoingActivity,
            suppressOnline: state.suppressOnline,
            suppressMessageReads: state.suppressMessageReads,
            suppressStoryViews: state.suppressStoryViews,
            goOfflineAutomatically: state.goOfflineAutomatically,
            readOnInteract: state.readOnInteract
        )
    }
}
