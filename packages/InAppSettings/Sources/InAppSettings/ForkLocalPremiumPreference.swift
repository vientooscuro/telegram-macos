import Foundation
import PlatformServices
import SwiftSignalKit
import TelegramCore

public enum ForkLocalPremiumPreference {
    private static let key = "ForkLocalPremiumPreference.enabled"
    private static let value = ValuePromise(UserDefaults.settings.bool(forKey: key), ignoreRepeated: true)

    public static var isEnabled: Bool {
        get { UserDefaults.settings.bool(forKey: key) }
        set {
            UserDefaults.settings.set(newValue, forKey: key)
            ForkLocalPremiumSettings.enabled = newValue
            value.set(newValue)
        }
    }

    public static var changed: Signal<Bool, NoError> { value.get() }

    public static func apply() {
        ForkLocalPremiumSettings.enabled = isEnabled
        value.set(isEnabled)
    }
}
