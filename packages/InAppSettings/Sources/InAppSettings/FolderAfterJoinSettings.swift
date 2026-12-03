import Foundation
import SwiftSignalKit

public extension FastSettings {
    private static let chooseFolderAfterJoinValue = ValuePromise(chooseFolderAfterJoin, ignoreRepeated: true)

    static var chooseFolderAfterJoin: Bool {
        get { UserDefaults.standard.bool(forKey: "kChooseFolderAfterJoin") }
        set {
            UserDefaults.standard.set(newValue, forKey: "kChooseFolderAfterJoin")
            chooseFolderAfterJoinValue.set(newValue)
        }
    }

    static var chooseFolderAfterJoinChanged: Signal<Bool, NoError> { chooseFolderAfterJoinValue.get() }
}
