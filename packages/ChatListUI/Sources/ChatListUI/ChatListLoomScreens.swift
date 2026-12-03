import Cocoa
import InputDataUI
import TelegramContext
import TGUIKit

public enum ChatListLoomScreens {
    public static func register() {
        LoomScreenRegistry.registerScreen("chatlist.folder_after_join", bundle: .module, requiresAccount: true) { _, _ in
            LoomScreenConfiguration()
        }
        AppActions.register(.offerFolderAfterJoin) { context, peerId in
            FolderAfterJoinCoordinator.observe(context: context, peerId: peerId)
        }
        LoomScreenRegistry.registerScreen("contacts.add", bundle: .module, requiresAccount: true) { _, arguments in
            guard let context = arguments.context else { return nil }
            return LoomScreenConfiguration(
                libraries: ContactsLoomLibrary.make(context: context)
            )
        }
        LoomScreenRegistry.register("main.update", bundle: .module, makeLibraries: { _, arguments in
            guard let update = arguments.native("update", as: MainUpdateContext.self) else {
                return nil
            }
            return MainShellLoomLibrary.make(update: update)
        })
        LoomScreenRegistry.registerScreen("chatlist.folders", bundle: .module, requiresAccount: true) { _, arguments in
            guard let context = arguments.context,
                  let folders = arguments.native("folders", as: ChatListLoomFoldersView.self) else {
                return nil
            }
            return LoomScreenConfiguration(
                libraries: ChatListChromeLoomLibrary.make(folders: folders),
                images: ChatListRowLoomMenu.emojiImages(context: context),
                configure: { controller in
                    (controller as? LoomScreenController)?.isEmbeddedPage = true
                }
            )
        }
    }
}
