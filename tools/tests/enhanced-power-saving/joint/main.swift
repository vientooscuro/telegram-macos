import Foundation

func check(_ value: @autoclosure () -> Bool, _ message: String) {
    if !value() { fatalError(message) }
}

func reload<T: Codable>(_ value: T) throws -> T {
    try JSONDecoder().decode(T.self, from: JSONEncoder().encode(value))
}

func reconcile(_ mode: LiteMode, _ state: inout ForkPowerSavingAccountState, _ media: inout ForkPowerSavingMedia) {
    state.reconcile(enabled: mode.enhancedPowerSaving, generation: mode.enhancedPowerSavingGeneration, revision: mode.enhancedPowerSavingRevision, media: &media)
}

let original = ForkPowerSavingMedia(gifs: true, videos: false, loopStickers: true)
let disabled = ForkPowerSavingMedia(gifs: false, videos: false, loopStickers: false)

do {
    var mode = LiteMode.standart
    let originalMode = mode
    var account = ForkPowerSavingAccountState()
    var media = original
    mode.updateEnhancedPowerSaving(true)
    reconcile(mode, &account, &media)
    media.videos = true
    mode.updateEnhancedPowerSaving(false)
    mode.updateEnhancedPowerSaving(true)
    check(mode.enhancedPowerSavingGeneration == 2, "second enable receives a new generation")
    reconcile(mode, &account, &media)
    check(media == disabled, "new generation disables edited media")
    check(account.snapshot == original, "new generation restores the previous snapshot before capturing")
    mode.updateEnhancedPowerSaving(false)
    reconcile(mode, &account, &media)
    check(media == original && account.snapshot == nil, "rapid on-off-on restores original media")
    check(mode.keys == originalMode.keys && mode.liquidGlassEnabled == originalMode.liquidGlassEnabled, "rapid on-off-on restores global settings")
}

do {
    var mode = LiteMode.standart
    let originalMode = mode
    var first = ForkPowerSavingAccountState()
    var second = ForkPowerSavingAccountState()
    var firstMedia = original
    let secondOriginal = ForkPowerSavingMedia(gifs: false, videos: true, loopStickers: false)
    var secondMedia = secondOriginal
    mode.updateEnhancedPowerSaving(true)
    reconcile(mode, &first, &firstMedia)
    mode = try reload(mode)
    first = try reload(first)
    second = try reload(second)
    firstMedia = try reload(firstMedia)
    secondMedia = try reload(secondMedia)
    reconcile(mode, &first, &firstMedia)
    reconcile(mode, &second, &secondMedia)
    check(firstMedia == disabled && secondMedia == disabled, "restart completes pending account reconciliation")
    check(first.snapshot == original && second.snapshot == secondOriginal, "restart preserves each account snapshot")
    mode.updateEnhancedPowerSaving(false)
    mode = try reload(mode)
    reconcile(mode, &first, &firstMedia)
    first = try reload(first)
    second = try reload(second)
    firstMedia = try reload(firstMedia)
    secondMedia = try reload(secondMedia)
    reconcile(mode, &first, &firstMedia)
    reconcile(mode, &second, &secondMedia)
    check(firstMedia == original && secondMedia == secondOriginal, "restart completes pending restore")
    check(first.snapshot == nil && second.snapshot == nil, "restored snapshots are cleared")
    check(mode.keys == originalMode.keys && mode.liquidGlassEnabled == originalMode.liquidGlassEnabled, "global snapshot restored")
}

do {
    var mode = LiteMode.standart
    var account = ForkPowerSavingAccountState()
    var media = original
    mode.updateEnhancedPowerSaving(true)
    mode.updateEnhancedPowerSaving(false)
    mode.updateEnhancedPowerSaving(true)
    mode = try reload(mode)
    reconcile(mode, &account, &media)
    check(media == disabled && account.snapshot == original, "coalesced on-off-on captures original settings")
    mode.updateEnhancedPowerSaving(false)
    reconcile(mode, &account, &media)
    check(media == original && account.snapshot == nil, "coalesced on-off-on restores original settings")
}

do {
    var mode = LiteMode.standart
    var account = ForkPowerSavingAccountState()
    var media = original
    mode.updateEnhancedPowerSaving(true)
    mode = try reload(mode)
    mode.updateEnhancedPowerSaving(false)
    mode = try reload(mode)
    reconcile(mode, &account, &media)
    check(media == original && account.snapshot == nil, "disable before first account reconciliation leaves media unchanged")
}

do {
    var account = ForkPowerSavingAccountState()
    var media = original
    account.reconcile(enabled: true, generation: 1, revision: 1, media: &media)
    account.applyUserEdit(enabled: false, generation: 1, revision: 2, media: &media) { value in
        value.gifs = false
        value.videos = true
    }
    account.reconcile(enabled: true, generation: 2, revision: 3, media: &media)
    account.reconcile(enabled: false, generation: 2, revision: 4, media: &media)
    check(media == ForkPowerSavingMedia(gifs: false, videos: true, loopStickers: true), "off-mode edit before observer becomes the next snapshot")
}

do {
    var account = ForkPowerSavingAccountState()
    var media = original
    account.reconcile(enabled: true, generation: 1, revision: 1, media: &media)
    account.reconcile(enabled: true, generation: 2, revision: 3, media: &media)
    account = try reload(account)
    account.applyUserEdit(enabled: false, generation: 1, revision: 2, media: &media) { value in
        value.gifs = false
        value.videos = true
    }
    check(media == disabled, "late off-mode edit keeps new mode effective")
    account.reconcile(enabled: false, generation: 2, revision: 4, media: &media)
    check(media == ForkPowerSavingMedia(gifs: false, videos: true, loopStickers: true), "late off-mode edit updates the next snapshot")
}

do {
    var account = ForkPowerSavingAccountState()
    var media = original
    account.reconcile(enabled: true, generation: 1, revision: 1, media: &media)
    account.reconcile(enabled: false, generation: 1, revision: 2, media: &media)
    account.reconcile(enabled: true, generation: 1, revision: 1, media: &media)
    check(media == original && account.snapshot == nil, "stale observer cannot reactivate an older generation")
    account.applyUserEdit(enabled: true, generation: 1, revision: 1, media: &media) { $0.videos = true }
    check(media == original, "late edit from the prior enabled period is discarded")
}
