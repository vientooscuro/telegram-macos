import AppKit
import InAppSettings

struct ChatGlassBubbleAppearance {
    let tint: NSColor
    let tintAlpha: CGFloat
    let rim: CGImage?
    let rimAlpha: CGFloat
    let dark: Bool

    static func make(style: GlassBubbleStyle, bubbleMode: Bool, glassAvailable: Bool, tint: NSColor,
                     dark: Bool, shape: CGImage?, scale: CGFloat) -> Self? {
        guard style.applies(bubbleMode: bubbleMode, glassAvailable: glassAvailable) else { return nil }
        let rim = style.rimAlpha > 0 ? shape.flatMap { ChatGlassBubbleRim.image(shape: $0, scale: scale) } : nil
        guard shape == nil || style.rimAlpha == 0 || rim != nil else { return nil }
        return Self(tint: tint, tintAlpha: CGFloat(style.tintAlpha), rim: rim, rimAlpha: CGFloat(style.rimAlpha), dark: dark)
    }
}
