struct ReplyDecorationPolicy {
    let hideStickerColors: Bool
    let hideStickerEmoji: Bool
    let hideStickerBackground: Bool
    let hidePremiumEmoji: Bool
    let disableColoredReplies: Bool

    func options(isSticker: Bool) -> (colors: Bool, emoji: Bool, background: Bool) {
        (colors: !disableColoredReplies && !(isSticker && hideStickerColors),
         emoji: !hidePremiumEmoji && !(isSticker && hideStickerEmoji),
         background: !(isSticker && hideStickerBackground))
    }
}
