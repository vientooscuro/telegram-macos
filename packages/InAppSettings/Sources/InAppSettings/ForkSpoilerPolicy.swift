public enum ForkSpoilerPolicy {
    public static func concealsMedia(spoiler: Bool, automatic: Bool, secret: Bool, sensitive: Bool, forced: Bool, revealed: Bool) -> Bool {
        !revealed && ((spoiler && (!automatic || secret)) || sensitive || forced)
    }
}
