import Foundation

enum GallerySecretTTLPolicy {
    enum Kind: Equatable {
        case autoclear
        case autoremove
    }

    struct Timer: Equatable {
        let kind: Kind
        let begin: Int32?
        let timeout: Int32
    }

    enum Action {
        case expire
        case tooltip
        case ignore
    }

    static func action(secret: Bool, enabled: Bool, expected: Timer, current: Timer?) -> Action {
        guard secret, expected == current else { return .ignore }
        guard canExpire(timer: expected, enabled: enabled) else { return .tooltip }
        return .expire
    }

    static func canExpire(timer: Timer, enabled: Bool) -> Bool {
        enabled && timer.begin != nil
    }

    static func label(timer: Timer, now: Int64, videoDuration: Double? = nil, videoStart: Int64? = nil) -> String {
        guard let begin = timer.begin else { return "🔥" }
        if timer.timeout == Int32.max { return "🔥" }
        let seconds: Int64
        if let videoDuration, videoDuration.isFinite, videoDuration >= 0, let videoStart {
            let duration = min(Double(Int32.max), max(videoDuration, Double(timer.timeout)))
            seconds = max(0, Int64(ceil(duration)) + videoStart - now)
        } else {
            seconds = max(0, Int64(begin) + Int64(timer.timeout) - now)
        }
        if seconds >= 3600 {
            return String(format: "%lld:%02lld:%02lld", seconds / 3600, (seconds / 60) % 60, seconds % 60)
        }
        return String(format: "%02lld:%02lld", seconds / 60, seconds % 60)
    }
}
