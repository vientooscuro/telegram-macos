import Foundation
import PlatformServices
import SwiftSignalKit

public enum PeerColorSaturation {
    private static let key = "accentColorSaturation"
    private static let value = ValuePromise<Int>(load(), ignoreRepeated: true)

    private static func load() -> Int {
        min(100, max(0, UserDefaults.settings.object(forKey: key) as? Int ?? 100))
    }

    public static var current: Int { load() }
    public static var changed: Signal<Int, NoError> { value.get() }

    public static func update(_ percent: Int) {
        let percent = min(100, max(0, percent))
        UserDefaults.settings.set(percent, forKey: key)
        value.set(percent)
    }
}
