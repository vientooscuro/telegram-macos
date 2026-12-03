func check(_ condition: @autoclosure () -> Bool) {
    precondition(condition())
}

check(!StoryProtectionPolicy.offersSave(restricted: true, live: false, bypass: false))
check(StoryProtectionPolicy.offersSave(restricted: true, live: false, bypass: true))
check(StoryProtectionPolicy.offersSave(restricted: false, live: false, bypass: false))
check(!StoryProtectionPolicy.offersSave(restricted: true, live: true, bypass: true))
check(!StoryProtectionPolicy.permitsSave(premium: false, bypass: false))
check(StoryProtectionPolicy.permitsSave(premium: false, bypass: true))
check(StoryProtectionPolicy.permitsSave(premium: true, bypass: false))
check(StoryProtectionPolicy.preventsCapture(restricted: true, own: false, bypass: false))
check(!StoryProtectionPolicy.preventsCapture(restricted: true, own: false, bypass: true))
check(!StoryProtectionPolicy.preventsCapture(restricted: true, own: true, bypass: false))
check(!StoryProtectionPolicy.preventsCapture(restricted: false, own: false, bypass: false))
print("story protection policy tests passed")
