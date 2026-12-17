import Foundation

struct RoundVideoCameraOption {
    let id: String
    let isPreferred: Bool
    var isRear = false
}

public enum RoundVideoCameraPolicy {
    static func switchCamera(apply: () -> Bool, configure: () -> Void, refreshConnection: () -> Void) -> Bool {
        let switched = apply()
        if switched { configure() }
        refreshConnection()
        return switched
    }

    static func select(_ options: [RoundVideoCameraOption], remembered: String?, remembers: Bool, startsWithRear: Bool = false) -> String? {
        if remembers, let remembered, options.contains(where: { $0.id == remembered }) { return remembered }
        if startsWithRear, let rear = options.first(where: \.isRear) { return rear.id }
        return options.first(where: \.isPreferred)?.id ?? options.first?.id
    }

    public static func zoom(_ start: CGFloat, magnification: CGFloat) -> CGFloat {
        guard start.isFinite, magnification.isFinite else { return 1 }
        return min(4, max(1, start * (1 + magnification)))
    }

    public static func resetsZoom(alwaysReset: Bool, keepZoom: Bool, cancelled: Bool, duration: TimeInterval?) -> Bool {
        if alwaysReset { return true }
        if keepZoom { return false }
        if cancelled { return true }
        if let duration, duration <= 0.5 { return false }
        return true
    }
}
