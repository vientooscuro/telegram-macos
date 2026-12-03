public enum ForkStoryMentionPolicy {
    public static func suppressesMention(hasMention: Bool, isReaction: Bool, enabled: Bool) -> Bool {
        enabled && hasMention && !isReaction
    }

    public static func allowsStoryCreation(disabled: Bool) -> Bool {
        !disabled
    }
}
