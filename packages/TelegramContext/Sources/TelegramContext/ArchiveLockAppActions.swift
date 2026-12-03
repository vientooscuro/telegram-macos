import InAppSettings
import Postbox
import SwiftSignalKit

public enum ArchiveLockPasswordMode: String {
    case unlock
    case set
    case change
    case remove
    case enableBiometrics
    case disableBiometrics
}

public extension AppAction where Input == Void, Output == ArchiveLockSession {
    static var archiveLockSession: Self { .init("archiveLock.session") }
}

public extension AppAction where Input == ArchiveLockPasswordMode, Output == Void {
    static var archiveLockShowPassword: Self { .init("archiveLock.showPassword") }
}

public extension AppAction where Input == (() -> Void), Output == Void {
    static var archiveLockOpen: Self { .init("archiveLock.open") }
}

public extension AppAction where Input == HiddenAccountOwner, Output == Void {
    static var archiveLockDidUnlock: Self { .init("archiveLock.didUnlock") }
}

public extension AppAction where Input == Void, Output == Void {
    static var archiveLockNow: Self { .init("archiveLock.now") }
}

public extension AppAction where Input == Void, Output == Bool {
    static var archiveLockBiometricsAvailable: Self { .init("archiveLock.biometricsAvailable") }
}

public extension AppAction where Input == Void, Output == Signal<[(id: Int64, title: String, hidden: Bool)], NoError> {
    static var archiveLockHiddenAccounts: Self { .init("archiveLock.hiddenAccounts") }
}

public extension AppAction where Input == (Int64, Bool), Output == Void {
    static var archiveLockSetAccountHidden: Self { .init("archiveLock.setAccountHidden") }
}

public extension AppAction where Input == Void, Output == Signal<Set<PeerId>, NoError> {
    static var archiveLockProtectedPeers: Self { .init("archiveLock.protectedPeers") }
}

public extension AppAction where Input == (PeerId, () -> Void), Output == Void {
    static var archiveLockOpenPeer: Self { .init("archiveLock.openPeer") }
}

public func withArchivePeerAccess(context: any AccountContextProtocol, peerId: PeerId, open: @escaping () -> Void) {
    if AppActions.perform(.archiveLockOpenPeer, context, (peerId, open)) == nil {
        open()
    }
}

public extension AppAction where Input == (PeerId, () -> Bool, () -> Void), Output == Void {
    static var archiveLockOpenGuardedPeer: Self { .init("archiveLock.openGuardedPeer") }
}

public func withGuardedArchivePeerAccess(context: any AccountContextProtocol, peerId: PeerId, canNavigate: @escaping () -> Bool, open: @escaping () -> Void) {
    guard canNavigate() else { return }
    _ = AppActions.perform(.archiveLockOpenGuardedPeer, context, (peerId, canNavigate, open))
}

public enum ScopedArchivePeerPolicy {
    public static func allowsBookmark(status: ArchiveLockSession.Status, expectedGeneration: UInt64, currentGeneration: UInt64) -> Bool {
        return expectedGeneration == currentGeneration && (status == .disabled || status == .unlocked)
    }

    public static func allowsRecent(status: ArchiveLockSession.Status, archived: Bool) -> Bool {
        return status == .disabled || !archived
    }
}

public extension AppAction where Input == (PeerId, UInt64, () -> Bool, () -> Void), Output == Void {
    static var archiveLockOpenBookmarkPeer: Self { .init("archiveLock.openBookmarkPeer") }
}

public func withBookmarkArchivePeerAccess(context: any AccountContextProtocol, peerId: PeerId, generation: UInt64, canNavigate: @escaping () -> Bool, open: @escaping () -> Void) {
    guard canNavigate() else { return }
    _ = AppActions.perform(.archiveLockOpenBookmarkPeer, context, (peerId, generation, canNavigate, open))
}
