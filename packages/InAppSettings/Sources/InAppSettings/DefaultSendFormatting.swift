import Foundation

public enum DefaultSendFormatting: Int, CaseIterable {
    case off
    case bold
    case italic
    case underline
    case strikethrough
    case spoiler

    public static var current: Self {
        get { Self(rawValue: UserDefaults.standard.integer(forKey: "DefaultSendFormatting")) ?? .off }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "DefaultSendFormatting") }
    }
}
