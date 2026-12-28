import Foundation
import PlatformServices
import SwiftSignalKit

public struct MessageMarkerPreferences: Equatable {
    public var deleted: String
    public var edited: String

    private static let deletedKey = "ForkDeletedMessageMark"
    private static let editedKey = "ForkEditedMessageMark"
    private static let value = ValuePromise<MessageMarkerPreferences>(load(), ignoreRepeated: true)

    private static func load() -> MessageMarkerPreferences {
        MessageMarkerPreferences(deleted: UserDefaults.settings.string(forKey: deletedKey) ?? "🧹", edited: UserDefaults.settings.string(forKey: editedKey) ?? "")
    }

    public static var current: MessageMarkerPreferences { load() }
    public static var changed: Signal<MessageMarkerPreferences, NoError> { value.get() }

    public static func update(deleted: String? = nil, edited: String? = nil) {
        if let deleted { UserDefaults.settings.set(deleted, forKey: deletedKey) }
        if let edited { UserDefaults.settings.set(edited, forKey: editedKey) }
        value.set(load())
    }
}
