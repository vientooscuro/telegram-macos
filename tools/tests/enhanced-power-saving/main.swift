import Foundation

func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fatalError(message)
    }
}

let original = ForkPowerSavingMedia(gifs: true, videos: false, loopStickers: true)
var account = ForkPowerSavingAccountState()
var media = original
account.reconcile(enabled: true, generation: 1, media: &media)
check(media == ForkPowerSavingMedia(gifs: false, videos: false, loopStickers: false), "enable")
media.videos = true
account.reconcile(enabled: true, generation: 1, media: &media)
check(media.videos, "do not overwrite edits within a generation")
let saved = try JSONEncoder().encode(account)
account = try JSONDecoder().decode(ForkPowerSavingAccountState.self, from: saved)
account.reconcile(enabled: false, generation: 1, media: &media)
check(media == original, "restore after reload")
check(account.snapshot == nil, "clear snapshot")
account.reconcile(enabled: true, generation: 2, media: &media)
media.gifs = true
account.reconcile(enabled: true, generation: 3, media: &media)
account.reconcile(enabled: false, generation: 3, media: &media)
check(media == original, "restore between skipped generations")

var first = ForkPowerSavingAccountState()
var second = ForkPowerSavingAccountState()
var firstMedia = ForkPowerSavingMedia(gifs: true, videos: true, loopStickers: false)
var secondMedia = ForkPowerSavingMedia(gifs: false, videos: true, loopStickers: true)
let firstOriginal = firstMedia
let secondOriginal = secondMedia
first.reconcile(enabled: true, generation: 4, media: &firstMedia)
first = try JSONDecoder().decode(ForkPowerSavingAccountState.self, from: JSONEncoder().encode(first))
first.reconcile(enabled: false, generation: 4, media: &firstMedia)
second.reconcile(enabled: false, generation: 4, media: &secondMedia)
check(firstMedia == firstOriginal, "restore the account reached before interruption")
check(secondMedia == secondOriginal, "do not overwrite the account not reached before interruption")
