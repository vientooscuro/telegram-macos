func check(_ condition: @autoclosure () -> Bool, _ name: String) {
    guard condition() else { fatalError(name) }
}

func state() -> ChatStayAtLatestRefreshState {
    ChatStayAtLatestRefreshState(enabled: true, isReload: true, hasPrevious: true, hasExplicitScroll: false, isBubbles: true, isLoading: false, hasLaterMessagesOrHole: false, isUserScrolling: false, isHoldingScrollTarget: false, distance: 0.9)
}

check(state().shouldStay, "eligible edge")
for offset in [-0.9, 0.0, 0.9] {
    var value = state()
    value.distance = offset
    check(value.shouldStay, "inclusive edge")
}
for offset in [-0.901, 0.901, .infinity, -.infinity, .nan] as [Double] {
    var value = state()
    value.distance = offset
    check(!value.shouldStay, "invalid or distant offset")
}
var missingDistance = state()
missingDistance.distance = nil
check(!missingDistance.shouldStay, "unknown offset")
for keyPath: WritableKeyPath<ChatStayAtLatestRefreshState, Bool> in [\.enabled, \.isReload, \.hasPrevious, \.isBubbles] {
    var value = state()
    value[keyPath: keyPath] = false
    check(!value.shouldStay, "required condition")
}
for keyPath: WritableKeyPath<ChatStayAtLatestRefreshState, Bool> in [\.hasExplicitScroll, \.isLoading, \.hasLaterMessagesOrHole, \.isUserScrolling, \.isHoldingScrollTarget] {
    var value = state()
    value[keyPath: keyPath] = true
    check(!value.shouldStay, "excluded condition")
}
let intent = ChatStayAtLatestRefreshIntent(locationId: 42, scrollRevision: 8)
check(intent.resolve(locationId: 42, scrollRevision: 8, state: state(), isLoading: false) == .apply, "matching intent")
check(intent.resolve(locationId: 41, scrollRevision: 8, state: state(), isLoading: false) == .cancel, "changed location")
check(intent.resolve(locationId: 42, scrollRevision: 9, state: state(), isLoading: false) == .cancel, "user moved")
var updated = state()
updated.isUserScrolling = true
check(intent.resolve(locationId: 42, scrollRevision: 8, state: updated, isLoading: false) == .cancel, "state changed")
check(intent.resolve(locationId: 42, scrollRevision: 8, state: state(), isLoading: true) == .wait, "loading keeps hole intent")
var genericUpdate = state()
genericUpdate.isReload = false
check(intent.resolve(locationId: 42, scrollRevision: 8, state: genericUpdate, isLoading: false) == .apply, "ready generic update retains hole reason")
check(isStayAtLatestReload(isUpdateVisible: true, hasSameLocation: true, isCurrentLocation: true), "same-window reload")
check(!isStayAtLatestReload(isUpdateVisible: true, hasSameLocation: false, isCurrentLocation: true), "new navigation is not reload")
check(!isStayAtLatestReload(isUpdateVisible: true, hasSameLocation: true, isCurrentLocation: false), "stale location")
check(isStayAtLatestUserScrolling(live: false, animated: false, tracking: false, engineTracking: false, glide: true), "glide prevents following")
check(!isStayAtLatestUserScrolling(live: false, animated: false, tracking: false, engineTracking: false, glide: false), "settled viewport")
print("Stay-at-latest policy checks passed")
