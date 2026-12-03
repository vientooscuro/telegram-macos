import Foundation

public struct GlassBubbleStyle: Equatable {
    public let enabled: Bool
    public let tint: Int
    public let rimTop: Int
    public let rimSides: Int
    public let rimBottom: Int

    public init(enabled: Bool = false, tint: Int = 25, rimTop: Int = 95, rimSides: Int = 20, rimBottom: Int = 55) {
        self.enabled = enabled
        self.tint = min(100, max(0, tint))
        self.rimTop = min(100, max(0, rimTop))
        self.rimSides = min(100, max(0, rimSides))
        self.rimBottom = min(100, max(0, rimBottom))
    }

    public var tintAlpha: Double { Double(tint) / 100 }
    public var rimAlpha: Double { Double(rimTop + rimSides + rimBottom) / 300 }

    public func applies(bubbleMode: Bool, glassAvailable: Bool) -> Bool {
        enabled && bubbleMode && glassAvailable
    }
}
