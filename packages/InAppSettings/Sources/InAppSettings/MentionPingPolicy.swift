public enum MentionPingPolicy {
    public static func bypassesMute(hasMention: Bool, isGroupOrChannel: Bool, isReaction: Bool, removePings: Bool) -> Bool {
        hasMention && (!removePings || !isGroupOrChannel || isReaction)
    }
}
