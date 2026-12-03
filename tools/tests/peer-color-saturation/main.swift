import AppKit

func components(_ color: NSColor) -> (CGFloat, CGFloat, CGFloat, CGFloat) {
    let color = color.usingColorSpace(.sRGB)!
    var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
    color.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
    return (h, s, b, a)
}
let original = NSColor(srgbRed: 0.8, green: 0.3, blue: 0.2, alpha: 0.4)
let input = components(original)
for percent in [0, 25, 50, 75, 100] {
    let output = components(PeerColorSaturationAdjustment.apply(original, percent: percent))
    precondition(abs(output.1 - input.1 * CGFloat(percent) / 100) < 0.0001)
    precondition(abs(output.2 - input.2) < 0.0001 && abs(output.3 - input.3) < 0.0001)
    if percent > 0 { precondition(abs(output.0 - input.0) < 0.0001) }
}
print("peer color saturation passed")
let colors = PeerNameColors.Colors(main: original, secondary: original.withAlphaComponent(0.6), tertiary: original.withAlphaComponent(0.8))
let adjusted = colors.adjustingSaturation(50)
precondition(abs(components(adjusted.main).1 - input.1 * 0.5) < 0.0001)
precondition(abs(components(adjusted.secondary!).3 - 0.6) < 0.0001)
precondition(abs(components(adjusted.tertiary!).3 - 0.8) < 0.0001)
precondition(colors.adjustingSaturation(100).main === original)
