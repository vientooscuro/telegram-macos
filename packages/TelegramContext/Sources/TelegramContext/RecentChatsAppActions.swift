import InAppSettings

public extension AppAction where Input == RecentChatLocation, Output == Void {
    static var openRecentChat: Self { .init("recentChats.open") }
}

public func canShowRecentChats(context: any AccountContextProtocol) -> Bool {
    guard FastSettings.recentChatsMenu, context.isCurrent, !context.isSupport, !context.isExternal else { return false }
    let status = AppActions.perform(.archiveLockSession, context)?.state.status(context.account.id)
    return status == nil || status == .disabled || status == .unlocked
}
