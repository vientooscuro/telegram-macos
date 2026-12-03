import InAppSettings

public enum RecentChatsAccessPolicy {
    public static func allows(status: ArchiveLockSession.Status?, expectedGeneration: UInt64, currentGeneration: UInt64) -> Bool {
        guard expectedGeneration == currentGeneration, let status else { return false }
        return status == .disabled || status == .unlocked
    }
}
