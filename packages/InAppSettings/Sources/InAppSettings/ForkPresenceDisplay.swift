import SwiftSignalKit

public struct ForkPresenceDisplay: Equatable {
    public let exactLastSeen: Bool
    public let relativeLastSeen: Bool

    public init(exactLastSeen: Bool, relativeLastSeen: Bool) {
        self.exactLastSeen = exactLastSeen
        self.relativeLastSeen = relativeLastSeen
    }

    public static var current: Self {
        Self(exactLastSeen: ForkChatDiagnosticPreference.exactLastSeen.isEnabled,
             relativeLastSeen: ForkChatDiagnosticPreference.relativeLastSeen.isEnabled)
    }

    public static var changed: Signal<Self, NoError> {
        ForkChatDiagnosticPreference.changed
        |> map { Self(exactLastSeen: $0.contains(.exactLastSeen), relativeLastSeen: $0.contains(.relativeLastSeen)) }
        |> distinctUntilChanged
    }

    public func expanded(_ defaultValue: Bool) -> Bool {
        exactLastSeen || (defaultValue && !relativeLastSeen)
    }

    public static func showsOfflineDot(enabled: Bool, online: Bool, hasTimer: Bool, isSubscription: Bool) -> Bool {
        enabled && !online && !hasTimer && !isSubscription
    }
}
