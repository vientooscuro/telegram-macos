import Foundation
import PlatformServices
import SwiftSignalKit

public enum StickerSizePreference {
    private static let key = "ForkStickerSizePercent"
    private static let value = ValuePromise<Int>(load(), ignoreRepeated: true)

    private static func load() -> Int {
        let stored = UserDefaults.settings.object(forKey: key) as? Int ?? 100
        return min(150, max(50, stored))
    }

    public static var current: Int { load() }
    public static var changed: Signal<Int, NoError> { value.get() }

    public static func update(_ percent: Int) {
        let percent = min(150, max(50, percent))
        UserDefaults.settings.set(percent, forKey: key)
        value.set(percent)
    }
}
