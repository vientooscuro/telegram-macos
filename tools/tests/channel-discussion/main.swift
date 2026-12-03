import Foundation

for enabled in [false, true] {
    for member in [false, true] {
        for peerLocation in [false, true] {
            for hasDiscussion in [false, true] {
                for newsEnabled in [false, true] {
                    for hidden in [false, true] {
                        let actual = ChannelDiscussionPolicy.shouldShow(enabled: enabled, member: member, peerLocation: peerLocation, hasDiscussion: hasDiscussion, newsEnabled: newsEnabled, hidden: hidden)
                        precondition(actual == (enabled && member && peerLocation && hasDiscussion && !newsEnabled && !hidden))
                    }
                }
            }
        }
    }
}
precondition(ChannelDiscussionPolicy.needsRefresh(previous: false, current: true))
precondition(ChannelDiscussionPolicy.needsRefresh(previous: true, current: false))
precondition(!ChannelDiscussionPolicy.needsRefresh(previous: true, current: true))
var generation = ChannelDiscussionRequestGeneration()
let firstRequest = generation.current
generation.invalidate()
precondition(!generation.isCurrent(firstRequest))
let secondRequest = generation.current
precondition(generation.isCurrent(secondRequest))
generation.invalidate()
precondition(!generation.isCurrent(secondRequest))
precondition(ChannelDiscussionPolicy.shouldUpdateButton(stateChanged: false, textPermissionChanged: false, discussionChanged: true))
precondition(ChannelDiscussionPolicy.shouldUpdateButton(stateChanged: true, textPermissionChanged: false, discussionChanged: false))
precondition(ChannelDiscussionPolicy.shouldUpdateButton(stateChanged: false, textPermissionChanged: true, discussionChanged: false))
precondition(!ChannelDiscussionPolicy.shouldUpdateButton(stateChanged: false, textPermissionChanged: false, discussionChanged: false))
print("channel discussion policy passed")
