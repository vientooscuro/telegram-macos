import AppKit

let width = 8
let ctx = CGContext(data: nil, width: width, height: width, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.setFillColor(NSColor.white.cgColor)
ctx.fill(CGRect(x: 1, y: 1, width: 6, height: 6))
let shape = ctx.makeImage()!
let enabled = GlassBubbleStyle(enabled: true)
precondition(ChatGlassBubbleAppearance.make(style: enabled, bubbleMode: false, glassAvailable: true, tint: .white, dark: false, shape: shape, scale: 1) == nil)
precondition(ChatGlassBubbleAppearance.make(style: enabled, bubbleMode: true, glassAvailable: false, tint: .white, dark: false, shape: shape, scale: 1) == nil)
let actual = ChatGlassBubbleAppearance.make(style: enabled, bubbleMode: true, glassAvailable: true, tint: .white, dark: false, shape: shape, scale: 1)!
precondition(actual.tintAlpha == 0.25 && actual.rim != nil && actual.rimAlpha > 0)
let darkAppearance = ChatGlassBubbleAppearance.make(style: enabled, bubbleMode: true, glassAvailable: true, tint: .black, dark: true, shape: shape, scale: 1)!
precondition(darkAppearance.tintAlpha == 0.25)
let noRim = GlassBubbleStyle(enabled: true, tint: 25, rimTop: 0, rimSides: 0, rimBottom: 0)
precondition(ChatGlassBubbleAppearance.make(style: noRim, bubbleMode: true, glassAvailable: true, tint: .white, dark: false, shape: shape, scale: 1)!.rim == nil)
print("Glass bubble appearance passed")
