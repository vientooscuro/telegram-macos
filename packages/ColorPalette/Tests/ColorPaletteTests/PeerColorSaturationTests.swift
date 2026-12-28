import ColorPalette
import Colors
import PlatformServices
import XCTest

final class PeerColorSaturationTests: XCTestCase {
    func testPalettePreservesHueBrightnessAndAlpha() {
        func components(_ color: PlatformColor) -> (CGFloat, CGFloat, CGFloat, CGFloat) {
            (color.hsb.hue, color.hsb.saturation, color.hsb.brightness, color.alpha)
        }
        let original = PlatformColor(red: 0.8, green: 0.3, blue: 0.2, alpha: 0.4)
        let input = components(original)
        for percent in [0, 25, 50, 75, 100] {
            let output = components(PeerColorSaturationAdjustment.apply(original, percent: percent))
            XCTAssert(abs(output.1 - input.1 * CGFloat(percent) / 100) < 0.0001)
            XCTAssert(abs(output.2 - input.2) < 0.0001 && abs(output.3 - input.3) < 0.0001)
            if percent > 0 { XCTAssert(abs(output.0 - input.0) < 0.0001) }
        }
        let colors = PeerNameColors.Colors(main: original, secondary: original.withAlphaComponent(0.6), tertiary: original.withAlphaComponent(0.8))
        let adjusted = colors.adjustingSaturation(50)
        XCTAssert(abs(components(adjusted.main).1 - input.1 * 0.5) < 0.0001)
        XCTAssert(abs(components(adjusted.secondary!).3 - 0.6) < 0.0001)
        XCTAssert(abs(components(adjusted.tertiary!).3 - 0.8) < 0.0001)
        XCTAssert(colors.adjustingSaturation(100).main == original)
    }
}
