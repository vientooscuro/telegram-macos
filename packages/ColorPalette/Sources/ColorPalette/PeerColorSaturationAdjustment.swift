import Colors
import Foundation
import PlatformServices

public enum PeerColorSaturationAdjustment {
    public static func apply(_ color: PlatformColor, percent: Int) -> PlatformColor {
        guard percent < 100 else { return color }
        return color.withMultiplied(hue: 1, saturation: CGFloat(max(0, percent)) / 100, brightness: 1)
    }
}

public extension PeerNameColors.Colors {
    func adjustingSaturation(_ percent: Int) -> PeerNameColors.Colors {
        guard percent < 100 else { return self }
        return PeerNameColors.Colors(
            main: PeerColorSaturationAdjustment.apply(main, percent: percent),
            secondary: secondary.map { PeerColorSaturationAdjustment.apply($0, percent: percent) },
            tertiary: tertiary.map { PeerColorSaturationAdjustment.apply($0, percent: percent) }
        )
    }
}
