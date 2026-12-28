import Foundation
import PlatformServices
import LoomCore
import InAppSettings

struct ChatGlassBubbleAppearance {
    let tint: PlatformColor
    let tintAlpha: CGFloat
    let shape: PlatformImage?
    let rim: PlatformImage?
    let rimAlpha: CGFloat
    let dark: Bool

    static func make(style: GlassBubbleStyle, bubbleMode: Bool, glassAvailable: Bool, tint: PlatformColor,
                     dark: Bool, shape: LoomPixelImage?, scale: CGFloat) -> Self? {
        guard style.applies(bubbleMode: bubbleMode, glassAvailable: glassAvailable) else { return nil }
        guard let factory = Platform.current.glass as? PlatformMaskedGlassFactory else { return nil }
        let mask = shape.flatMap { Platform.current.image($0) }
        guard shape == nil || mask != nil else { return nil }
        let rim = style.rimAlpha > 0 ? mask.flatMap { factory.rim(shape: $0, scale: scale) } : nil
        guard shape == nil || style.rimAlpha == 0 || rim != nil else { return nil }
        return Self(tint: tint, tintAlpha: CGFloat(style.tintAlpha), shape: mask, rim: rim, rimAlpha: CGFloat(style.rimAlpha), dark: dark)
    }
}
