func check(_ condition: @autoclosure () -> Bool) { precondition(condition()) }
check(ForkSpoilerPolicy.concealsMedia(spoiler: true, automatic: false, secret: false, sensitive: false, forced: false, revealed: false))
check(!ForkSpoilerPolicy.concealsMedia(spoiler: true, automatic: true, secret: false, sensitive: false, forced: false, revealed: false))
check(ForkSpoilerPolicy.concealsMedia(spoiler: true, automatic: true, secret: true, sensitive: false, forced: false, revealed: false))
check(ForkSpoilerPolicy.concealsMedia(spoiler: true, automatic: true, secret: false, sensitive: true, forced: false, revealed: false))
check(ForkSpoilerPolicy.concealsMedia(spoiler: false, automatic: true, secret: false, sensitive: false, forced: true, revealed: false))
check(!ForkSpoilerPolicy.concealsMedia(spoiler: true, automatic: false, secret: false, sensitive: false, forced: false, revealed: true))
