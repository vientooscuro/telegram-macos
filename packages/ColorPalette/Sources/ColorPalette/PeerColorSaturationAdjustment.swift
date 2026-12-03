import AppKit

public enum PeerColorSaturationAdjustment {
    public static func apply(_ color: NSColor, percent: Int) -> NSColor {
        let fraction = CGFloat(min(100, max(0, percent))) / 100
        guard fraction < 1, let rgb = color.usingColorSpace(.sRGB) else { return color }
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        var alpha: CGFloat = 0
        rgb.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        return NSColor(hue: hue, saturation: saturation * fraction, brightness: brightness, alpha: alpha)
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
