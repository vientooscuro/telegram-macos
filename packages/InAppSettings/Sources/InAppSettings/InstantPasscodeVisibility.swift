public struct InstantPasscodeVisibility {
    private var wasVisible: Bool?
    private var wasActive = false

    public init() {}

    public mutating func update(visible: Bool, enabled: Bool) -> Bool {
        let shouldLock = wasVisible == true && !visible && enabled
        wasVisible = visible
        return shouldLock
    }

    public mutating func becameActive() {
        wasActive = true
    }

    public static func isSystemUI(bundleIdentifier: String?) -> Bool {
        let identifier = bundleIdentifier ?? ""
        return ["com.apple.SecurityAgent", "com.apple.LocalAuthentication.UIAgent", "com.apple.systemuiserver", "com.apple.controlcenter", "com.apple.notificationcenterui", "com.apple.loginwindow", "com.apple.Spotlight"].contains(identifier)
    }

    public mutating func activatedOther(isInteractive: Bool, isSystemUI: Bool, enabled: Bool) -> Bool {
        guard isInteractive, !isSystemUI, wasActive else { return false }
        wasActive = false
        return enabled
    }
}

public final class InstantPasscodeWindowGate {
    private var pending: [() -> Void] = []
    private var generation: UInt64 = 0
    private var request: UInt64?
    private var accepted = false

    public init() {}

    public func perform(locked: Bool, action: @escaping () -> Void) {
        if locked || request != nil {
            pending.append(action)
        } else {
            action()
        }
    }

    public func beginRequest() -> UInt64 {
        generation &+= 1
        request = generation
        accepted = false
        return generation
    }

    public func resolve(_ token: UInt64, accepted: Bool, locked: Bool) {
        guard request == token else { return }
        if accepted {
            self.accepted = true
        } else {
            request = nil
            if !locked { unlocked() }
        }
    }

    public func published(locked: Bool) {
        if locked || accepted {
            request = nil
            accepted = false
        }
        if !locked && request == nil { unlocked() }
    }

    public func unlocked() {
        guard request == nil else { return }
        let actions = pending
        pending.removeAll()
        for action in actions {
            if request != nil {
                pending.append(action)
            } else {
                action()
            }
        }
    }
}
