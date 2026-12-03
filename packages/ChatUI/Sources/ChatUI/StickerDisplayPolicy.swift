enum StickerDisplayPolicy {
    static func hidesStatus(enabled: Bool, isSticker: Bool, hasReactions: Bool, isSending: Bool, isFailed: Bool) -> Bool {
        enabled && isSticker && !hasReactions && !isSending && !isFailed
    }
}
