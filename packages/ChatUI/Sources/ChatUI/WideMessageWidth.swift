import Foundation

enum WideMessageWidth {
    static func limit(rowWidth: CGFloat, available: CGFloat, enabled: Bool) -> CGFloat {
        min(available, enabled ? max(450, floor(rowWidth * 0.77)) : 450)
    }
    static func listLimit(rowWidth: CGFloat, enabled: Bool) -> CGFloat {
        min(rowWidth, enabled ? max(800, floor(rowWidth * 0.77)) : 800)
    }

    static func videoLimit(available: CGFloat, enabled: Bool) -> CGFloat {
        enabled ? available : min(420, available)
    }
}

enum WideMediaDimensions {
    static func size(columnWidth: CGFloat, baseline: CGSize, isChannel: Bool, enabled: Bool) -> CGSize {
        guard enabled, columnWidth > baseline.width, baseline.width > 0 else { return baseline }
        return CGSize(width: columnWidth, height: isChannel ? floor(baseline.height * columnWidth / baseline.width) : baseline.height)
    }
}
