import Foundation

public enum SmartStickerIndexStatus: Equatable {
    case off
    case loading
    case unavailable
    case background
    case thermal
    case lowPower
    case externalPower
    case quota
    case cacheBusy
    case tooManyStickers
    case incompatibleModel
    case languageMismatch
    case unreadableCache
    case persistence
    case accountBusy
    case indexing(done: Int, total: Int)
    case failed(skipped: Int)
    case ready
}

public enum SmartStickerIndexStatuses {
    public static let didChange = Notification.Name("org.telegram.smartStickerIndexStatusDidChange")
    private static let queue = DispatchQueue(label: "SmartStickerIndexStatuses")
    private static var values: [Int64: SmartStickerIndexStatus] = [:]

    public static func status(account: Int64) -> SmartStickerIndexStatus {
        queue.sync { values[account] ?? .off }
    }

    public static func update(account: Int64, status: SmartStickerIndexStatus) {
        let changed = queue.sync { () -> Bool in
            guard (values[account] ?? .off) != status else { return false }
            if status == .off { values.removeValue(forKey: account) } else { values[account] = status }
            return true
        }
        if changed {
            DispatchQueue.main.async { NotificationCenter.default.post(name: didChange, object: nil) }
        }
    }
}
