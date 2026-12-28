import InputDataUI
import InAppSettings
import LoomCore
import LoomTelegram
import SwiftSignalKit

final class MessageMenuSettingsLoomLibrary: LoomBoundLibrary {
    private let libraries: LoomLibraries
    init?(_ arguments: LoomScreenArguments) {
        libraries = Self.make()
    }
    func bind(_ screen: inout LoomScreenConfiguration) { screen.libraries = screen.libraries?.merged(with: libraries) ?? libraries }

    static func make() -> LoomLibraries {
        let libraries = LoomLibraries([LoomTelegramLibraries.library("messageMenuSettings")])
        libraries.implementSource("messageMenuSettings.state") { _, _, update in
            let disposable = (MessageMenuPreferences.changed |> deliverOnMainQueue).start(next: { settings in
                let ordered = settings.orderedItems
                let movableCount = ordered.lazy.filter(\.isMovable).count
                let rows = ordered.enumerated().map { index, action in
                    Value.record([
                        "id": .string(action.rawValue), "label": .string(title(action)), "shown": .bool(settings.isShown(action)),
                        "movable": .bool(action.isMovable), "up": .bool(action.isMovable && index > 0), "down": .bool(action.isMovable && index + 1 < movableCount)
                    ])
                }
                update(.list(rows))
            })
            return { disposable.dispose() }
        }
        libraries.implementAction("messageMenuSettings.toggle") { args, _ in
            guard let id = args.first?.text, let action = MessageMenuAction(rawValue: id) else { return }
            var settings = MessageMenuPreferences.current
            settings.setShown(!settings.isShown(action), for: action)
            settings.save()
        }
        libraries.implementAction("messageMenuSettings.move") { args, _ in
            guard args.count == 2, let action = MessageMenuAction(rawValue: args[0].text),
                  let offset = args[1].asInt else { return }
            var settings = MessageMenuPreferences.current
            settings.move(action, by: offset)
            settings.save()
        }
        libraries.implementAction("messageMenuSettings.reset") { _, _ in
            var settings = MessageMenuPreferences.current
            settings.resetAppearance()
            settings.save()
        }
        return libraries
    }

    private static func title(_ action: MessageMenuAction) -> String {
        switch action {
        case .reply: return L.message.contextReply1
        case .copy: return L.context.copy
        case .translate: return L.chat.contextTranslate
        case .saveMedia: return L.chat.contextSaveMedia
        case .saveToFiles: return L.messageMenu.saveToFiles
        case .saveStickerToPhotos:
            if #available(macOS 11, *) { return L.stickerExport.saveToPhotos }
            return L.stickerExport.exportFile
        case .viewReplies: return L.messageMenu.viewReplies
        case .edit: return L.message.contextEdit
        case .editHistory: return L.chat.editHistoryTitle
        case .pin: return L.message.contextPin
        case .copyLink: return L.messageContext.copyMessageLink1
        case .saveGif: return L.message.contextSaveGif
        case .forward: return L.message.contextForward
        case .mediaInfo: return L.messageInfo.title
        case .saveToSavedMessages: return L.messageMenu.saveToSavedMessages
        case .bookmarks: return L.chat.bookmarksTitle
        case .selectFromAuthor: return L.messageMenu.selectFromAuthor
        case .repeatMessage: return L.messageMenu.`repeat`
        case .summarize: return L.chat.contextSummarize
        case .messageJson: return L.messageInfo.json
        case .report: return L.message.contextReport
        case .statistics: return L.chat.contextViewStatistics
        case .delete: return L.message.contextDelete
        case .select: return L.message.contextSelect
        }
    }
}
