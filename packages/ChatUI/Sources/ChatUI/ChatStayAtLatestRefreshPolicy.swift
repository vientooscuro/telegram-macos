struct ChatStayAtLatestRefreshState {
    var enabled: Bool
    var isReload: Bool
    var hasPrevious: Bool
    var hasExplicitScroll: Bool
    var isBubbles: Bool
    var isLoading: Bool
    var hasLaterMessagesOrHole: Bool
    var isUserScrolling: Bool
    var isHoldingScrollTarget: Bool
    var distance: Double?

    var shouldStay: Bool {
        guard enabled, isReload, hasPrevious, !hasExplicitScroll, isBubbles, !isLoading,
              !hasLaterMessagesOrHole, !isUserScrolling, !isHoldingScrollTarget, let distance else {
            return false
        }
        return distance.isFinite && abs(distance) <= 0.9
    }
}

struct ChatStayAtLatestRefreshIntent {
    let locationId: Int32
    let scrollRevision: UInt64

    enum Resolution {
        case wait
        case apply
        case cancel
    }

    func resolve(locationId: Int32, scrollRevision: UInt64, state: ChatStayAtLatestRefreshState, isLoading: Bool) -> Resolution {
        guard self.locationId == locationId, self.scrollRevision == scrollRevision else { return .cancel }
        if isLoading { return .wait }
        var refreshState = state
        refreshState.isReload = true
        return refreshState.shouldStay ? .apply : .cancel
    }
}

func isStayAtLatestReload(isUpdateVisible: Bool, hasSameLocation: Bool, isCurrentLocation: Bool) -> Bool {
    isUpdateVisible && hasSameLocation && isCurrentLocation
}

func isStayAtLatestUserScrolling(live: Bool, animated: Bool, tracking: Bool, engineTracking: Bool, glide: Bool) -> Bool {
    live || animated || tracking || engineTracking || glide
}
