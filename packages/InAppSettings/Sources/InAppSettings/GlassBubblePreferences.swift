import Foundation
import PlatformServices
import SwiftSignalKit

public enum GlassBubblePreferences {
    private static let enabledKey = "glassBubbles"
    private static let tintKey = "glassBubbleTint"
    private static let topKey = "glassBubbleRimTop"
    private static let sidesKey = "glassBubbleRimSides"
    private static let bottomKey = "glassBubbleRimBottom"
    private static let snapshot = Atomic<GlassBubbleStyle>(value: load())
    private static let value = ValuePromise<GlassBubbleStyle>(snapshot.with { $0 }, ignoreRepeated: true)

    private static func load() -> GlassBubbleStyle {
        let defaults = UserDefaults.settings
        return GlassBubbleStyle(
            enabled: defaults.object(forKey: enabledKey) as? Bool ?? false,
            tint: defaults.object(forKey: tintKey) as? Int ?? 25,
            rimTop: defaults.object(forKey: topKey) as? Int ?? 95,
            rimSides: defaults.object(forKey: sidesKey) as? Int ?? 20,
            rimBottom: defaults.object(forKey: bottomKey) as? Int ?? 55
        )
    }

    public static var current: GlassBubbleStyle { snapshot.with { $0 } }
    public static var changed: Signal<GlassBubbleStyle, NoError> { value.get() }

    public static func update(_ style: GlassBubbleStyle) {
        let defaults = UserDefaults.settings
        defaults.set(style.enabled, forKey: enabledKey)
        defaults.set(style.tint, forKey: tintKey)
        defaults.set(style.rimTop, forKey: topKey)
        defaults.set(style.rimSides, forKey: sidesKey)
        defaults.set(style.rimBottom, forKey: bottomKey)
        _ = snapshot.swap(style)
        value.set(style)
    }
}
