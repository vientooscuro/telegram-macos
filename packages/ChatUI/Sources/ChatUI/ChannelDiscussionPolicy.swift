enum ChannelDiscussionPolicy {
    static func needsRefresh(previous: Bool, current: Bool) -> Bool {
        previous != current
    }

    static func shouldUpdateButton(stateChanged: Bool, textPermissionChanged: Bool, discussionChanged: Bool) -> Bool {
        stateChanged || textPermissionChanged || discussionChanged
    }

    static func shouldShow(enabled: Bool, member: Bool, peerLocation: Bool, hasDiscussion: Bool, newsEnabled: Bool, hidden: Bool) -> Bool {
        enabled && member && peerLocation && hasDiscussion && !newsEnabled && !hidden
    }
}

struct ChannelDiscussionRequestGeneration {
    private var value: UInt64 = 0

    mutating func invalidate() {
        value &+= 1
    }

    var current: UInt64 { value }

    func isCurrent(_ generation: UInt64) -> Bool {
        generation == value
    }
}
