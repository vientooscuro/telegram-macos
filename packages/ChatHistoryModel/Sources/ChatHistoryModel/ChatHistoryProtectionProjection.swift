public enum ChatHistoryProtectionProjection {
    public static func bypass(enabled: Bool, isSecret: Bool) -> Bool {
        return enabled && !isSecret
    }
}
