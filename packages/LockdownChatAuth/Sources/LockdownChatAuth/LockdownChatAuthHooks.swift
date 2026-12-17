import LockdownMode
import TGUIKit
import SwiftSignalKit

public struct LockdownChatAuthHooks {
    public let confirmCategory: (Window, LockdownMode.Category, LockdownMode.Scope, String, String, String, String, Bool, @escaping (Bool) -> Void) -> Void

    public let confirmGuardedCategory: (Window, LockdownMode.Category, LockdownMode.Scope, String, String, String, String, Bool, Signal<Bool, NoError>, @escaping (Bool) -> Void) -> Void

    public init(
        confirmCategory: @escaping (Window, LockdownMode.Category, LockdownMode.Scope, String, String, String, String, Bool, @escaping (Bool) -> Void) -> Void = { _, _, _, _, _, _, _, _, completion in
            completion(false)
        },
        confirmGuardedCategory: @escaping (Window, LockdownMode.Category, LockdownMode.Scope, String, String, String, String, Bool, Signal<Bool, NoError>, @escaping (Bool) -> Void) -> Void = { _, _, _, _, _, _, _, _, _, completion in
            completion(false)
        }
    ) {
        self.confirmGuardedCategory = confirmGuardedCategory
        self.confirmCategory = confirmCategory
    }

    private static var installed: LockdownChatAuthHooks?

    public static var shared: LockdownChatAuthHooks {
        installed ?? LockdownChatAuthHooks()
    }

    public static func install(_ hooks: LockdownChatAuthHooks) {
        installed = hooks
    }
}
