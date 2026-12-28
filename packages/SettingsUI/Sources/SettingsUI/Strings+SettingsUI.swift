import Foundation
import Localization

enum L {
    enum chat {
        static var bookmarksTitle: String { Localization.translate(key: "Chat.Bookmarks.Title", hash: 0x39c330b78b22edc7) }
        static var contextSaveMedia: String { Localization.translate(key: "Chat.Context.SaveMedia", hash: 0x24abf6b7fece6c3a) }
        static var contextSummarize: String { Localization.translate(key: "Chat.Context.Summarize", hash: 0xb5cb23b5621d990f) }
        static var contextTranslate: String { Localization.translate(key: "Chat.Context.Translate", hash: 0x92283b89b58c2fee) }
        static var contextViewStatistics: String { Localization.translate(key: "Chat.Context.ViewStatistics", hash: 0xbf06278b5dc59ffc) }
        static var editHistoryTitle: String { Localization.translate(key: "Chat.EditHistory.Title", hash: 0x7cfba50add1d578c) }
    }

    enum context {
        static var copy: String { Localization.translate(key: "Context.Copy", hash: 0x3a9c73019ed20c93) }
    }

    enum generalSettings {
        static var glassBubbles: String { Localization.translate(key: "GeneralSettings.GlassBubbles", hash: 0x28ab79138fd77380) }
        static var glassBubblesRimBottom: String { Localization.translate(key: "GeneralSettings.GlassBubbles.RimBottom", hash: 0x58a5278c690b4391) }
        static var glassBubblesRimSides: String { Localization.translate(key: "GeneralSettings.GlassBubbles.RimSides", hash: 0x4a4378127c5e48c8) }
        static var glassBubblesRimTop: String { Localization.translate(key: "GeneralSettings.GlassBubbles.RimTop", hash: 0x7479dea46f64bde0) }
        static var glassBubblesTint: String { Localization.translate(key: "GeneralSettings.GlassBubbles.Tint", hash: 0xaf879d8421f7a750) }
        static var outgoingPhotoQuality: String { Localization.translate(key: "GeneralSettings.OutgoingPhotoQuality", hash: 0x5efd5480c28c0695) }
        static var peerColorSaturation: String { Localization.translate(key: "GeneralSettings.PeerColorSaturation", hash: 0x6dab23ec1ffeae4a) }
    }

    enum loomDeveloper {
        static var title: String { Localization.translate(key: "LoomDeveloper.Title", hash: 0x2e1816b242968350) }
        static func toolsOpenFolder(_ p1: String) -> String { Localization.translate(key: "LoomDeveloper.ToolsOpenFolder", hash: 0x187d540ae3f65e71, [p1]) }
    }

    enum message {
        static var contextDelete: String { Localization.translate(key: "Message.Context.Delete", hash: 0x98a7312a9c7af11b) }
        static var contextEdit: String { Localization.translate(key: "Message.Context.Edit", hash: 0x6ad46a894110d4ea) }
        static var contextForward: String { Localization.translate(key: "Message.Context.Forward", hash: 0x75663717db532b6e) }
        static var contextPin: String { Localization.translate(key: "Message.Context.Pin", hash: 0xcda5d2986dc8b6ce) }
        static var contextReply1: String { Localization.translate(key: "Message.Context.Reply1", hash: 0x81c2ab874105eadd) }
        static var contextReport: String { Localization.translate(key: "Message.Context.Report", hash: 0xaefad28e49f6f37c) }
        static var contextSaveGif: String { Localization.translate(key: "Message.Context.SaveGif", hash: 0x5a7e235501d7e27f) }
        static var contextSelect: String { Localization.translate(key: "Message.Context.Select", hash: 0xb5ea8fb04be1be8d) }
    }

    enum messageContext {
        static var copyMessageLink1: String { Localization.translate(key: "MessageContext.CopyMessageLink1", hash: 0x66792ef2bcb944c9) }
    }

    enum messageInfo {
        static var json: String { Localization.translate(key: "MessageInfo.JSON", hash: 0x6ce3391bcb784a27) }
        static var title: String { Localization.translate(key: "MessageInfo.Title", hash: 0xe0cb722389af32d4) }
    }

    enum messageMenu {
        static var `repeat`: String { Localization.translate(key: "MessageMenu.Repeat", hash: 0xe3ed8c1fe95f4ae5) }
        static var saveToFiles: String { Localization.translate(key: "MessageMenu.SaveToFiles", hash: 0xd9d8f4e764607d3f) }
        static var saveToSavedMessages: String { Localization.translate(key: "MessageMenu.SaveToSavedMessages", hash: 0x56024901dd507bcc) }
        static var selectFromAuthor: String { Localization.translate(key: "MessageMenu.SelectFromAuthor", hash: 0x061f384016a800b5) }
        static var viewReplies: String { Localization.translate(key: "MessageMenu.ViewReplies", hash: 0x5f8b4c3dbf6eed4f) }
    }

    enum stickerExport {
        static var exportFile: String { Localization.translate(key: "StickerExport.ExportFile", hash: 0x81dc5a6e13eee62f) }
        static var saveToPhotos: String { Localization.translate(key: "StickerExport.SaveToPhotos", hash: 0xf2f4dbfa8f7c5b29) }
    }

    enum unscoped {
        static var unknownError: String { Localization.translate(key: "UnknownError", hash: 0xd3270e8817544a96) }
    }
}
