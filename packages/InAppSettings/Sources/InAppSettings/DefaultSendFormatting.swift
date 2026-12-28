import Foundation
import PlatformServices

public enum DefaultSendFormatting: Int, CaseIterable {
    case off
    case bold
    case italic
    case underline
    case strikethrough
    case spoiler

    public static var current: Self {
        get { Self(rawValue: UserDefaults.settings.integer(forKey: "DefaultSendFormatting")) ?? .off }
        set { UserDefaults.settings.set(newValue.rawValue, forKey: "DefaultSendFormatting") }
    }
}
