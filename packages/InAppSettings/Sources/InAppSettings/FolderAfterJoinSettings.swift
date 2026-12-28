import Foundation
import PlatformServices
import SwiftSignalKit

public extension FastSettings {
    private static let chooseFolderAfterJoinValue = ValuePromise(chooseFolderAfterJoin, ignoreRepeated: true)

    static var chooseFolderAfterJoin: Bool {
        get { UserDefaults.settings.bool(forKey: "kChooseFolderAfterJoin") }
        set {
            UserDefaults.settings.set(newValue, forKey: "kChooseFolderAfterJoin")
            chooseFolderAfterJoinValue.set(newValue)
        }
    }

    static var chooseFolderAfterJoinChanged: Signal<Bool, NoError> { chooseFolderAfterJoinValue.get() }
}
