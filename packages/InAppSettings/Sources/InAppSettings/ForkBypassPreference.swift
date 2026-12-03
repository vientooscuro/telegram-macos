import Foundation
import SwiftSignalKit
import TelegramCore

public enum ForkBypassPreference {
    private static let key = "ForkMediaPreference.bypassDownloadRestrictions"
    private static let value = ValuePromise(read(from: .standard), ignoreRepeated: true)

    public static var isEnabled: Bool {
        get { read(from: .standard) }
        set { write(newValue, to: .standard) }
    }

    public static var changed: Signal<Bool, NoError> { value.get() }

    static func read(from defaults: UserDefaults) -> Bool {
        return defaults.object(forKey: key) as? Bool ?? true
    }

    static func write(_ enabled: Bool, to defaults: UserDefaults) {
        defaults.set(enabled, forKey: key)
        apply(from: defaults)
    }

    static func apply(from defaults: UserDefaults = .standard) {
        let enabled = read(from: defaults)
        ForkBypassDownloadRestrictionsSettings.enabled = enabled
        value.set(enabled)
    }
}
