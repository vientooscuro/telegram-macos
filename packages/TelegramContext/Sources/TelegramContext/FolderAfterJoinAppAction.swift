import Postbox

public extension AppAction where Input == PeerId, Output == Void {
    static var offerFolderAfterJoin: Self { .init("chatList.offerFolderAfterJoin") }
}
