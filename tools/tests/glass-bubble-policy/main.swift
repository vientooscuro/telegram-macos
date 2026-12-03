import Foundation

let defaults = GlassBubbleStyle()
precondition(!defaults.enabled)
precondition(defaults.tint == 25 && defaults.rimTop == 95 && defaults.rimSides == 20 && defaults.rimBottom == 55)
let clamped = GlassBubbleStyle(enabled: true, tint: -2, rimTop: 120, rimSides: 10, rimBottom: 50)
precondition(clamped.tint == 0 && clamped.rimTop == 100 && clamped.rimSides == 10 && clamped.rimBottom == 50)
precondition(abs(clamped.rimAlpha - (1.0 + 0.1 + 0.5) / 3) < 0.00001)
precondition(!defaults.applies(bubbleMode: true, glassAvailable: true))
precondition(!clamped.applies(bubbleMode: false, glassAvailable: true))
precondition(!clamped.applies(bubbleMode: true, glassAvailable: false))
precondition(clamped.applies(bubbleMode: true, glassAvailable: true))
precondition(defaults.tintAlpha == 0.25)
print("Glass bubble policy passed")
