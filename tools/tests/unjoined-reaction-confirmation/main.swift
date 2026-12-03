import Foundation

func check(_ value: @autoclosure () -> Bool, _ reason: String) {
    precondition(value(), reason)
}

check(UnjoinedReactionConfirmationGate.requiresConfirmation(enabled: true, isUnjoinedChannel: true, isRemoving: false, isStars: false), "unjoined channel must prompt")
for (enabled, channel, removing, stars) in [(false, true, false, false), (true, false, false, false), (true, true, true, false), (true, true, false, true)] {
    check(!UnjoinedReactionConfirmationGate.requiresConfirmation(enabled: enabled, isUnjoinedChannel: channel, isRemoving: removing, isStars: stars), "unaffected reaction must not prompt")
}
var pending: (() -> Void)?
var sends = 0
var valid = true
UnjoinedReactionConfirmationGate.perform(requiresConfirmation: true, isCurrent: { valid }, present: { pending = $0 }, send: { sends += 1 })
check(sends == 0 && pending != nil, "must wait for confirmation")
pending?()
pending?()
check(sends == 1, "confirmation must send once")
pending = nil
UnjoinedReactionConfirmationGate.perform(requiresConfirmation: true, isCurrent: { valid }, present: { pending = $0 }, send: { sends += 1 })
valid = false
pending?()
check(sends == 1, "stale confirmation must not send")
UnjoinedReactionConfirmationGate.perform(requiresConfirmation: false, isCurrent: { false }, present: { _ in preconditionFailure("unexpected confirmation") }, send: { sends += 1 })
check(sends == 2, "unaffected action must send immediately")
print("unjoined reaction confirmation checks passed")

let all: UnjoinedReactionConfirmationGate.Allowed<String> = .all
let limited: UnjoinedReactionConfirmationGate.Allowed<String> = .limited(["👍"])
let empty: UnjoinedReactionConfirmationGate.Allowed<String> = .empty
func permits(_ reaction: String, _ existing: Set<String> = [], _ maximum: Int = 11, _ broadcast: Bool, _ available: Set<String> = [], _ allowed: UnjoinedReactionConfirmationGate.Allowed<String> = .all) -> Bool {
    UnjoinedReactionConfirmationGate.permits(reaction, existing: existing, maximum: maximum, isBroadcast: broadcast, available: available, allowed: allowed)
}
check(permits("custom", [], 11, false), "unknown/all in group permits custom")
check(!permits("custom", [], 11, true, ["👍"]), "unknown/all in broadcast limits to available")
check(permits("👍", [], 11, true, ["👍"]), "available broadcast reaction")
check(permits("👍", [], 11, false, [], limited), "limited includes reaction")
check(!permits("custom", [], 11, false, [], limited), "limited excludes reaction")
check(!permits("👍", [], 11, false, [], empty), "empty excludes new reaction")
check(!permits("new", ["👍"], 1, false, [], all), "maximum blocks new distinct reaction")
check(permits("👍", ["👍"], 1, false, [], empty), "existing reaction is allowed even at limit")
print("reaction availability checks passed")
