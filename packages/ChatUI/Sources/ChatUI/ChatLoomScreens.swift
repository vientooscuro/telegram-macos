import InputDataUI
import LoomCore
import Postbox
import TelegramContext
import TelegramCore

public enum ChatLoomScreens {
    public static func register() {
        LoomScreenRegistry.register("chat.bookmarks", bundle: .module, makeLibraries: { context, arguments in
            MessageBookmarksLoomLibrary.make(context: context, editing: arguments.native("messageId", as: MessageId.self), initialGeneration: arguments.native("archiveGeneration", as: UInt64.self), scope: arguments.native("accessScope", as: BookmarkAccessScope.self))
        })
        LoomScreenRegistry.register("chat.declinesuggestpost", bundle: .module)
        LoomScreenRegistry.register("chat.deleted_archive", bundle: .module, makeLibraries: { context, arguments in
            guard let peerId = arguments.native("peerId", as: PeerId.self) else { return nil }
            return DeletedArchiveLoomLibrary.make(context: context, peerId: peerId)
        })
        LoomScreenRegistry.register("chat.deleted_catalog", bundle: .module, makeLibraries: { context, _ in
            DeletedCatalogLoomLibrary.make(context: context)
        })
        LoomScreenRegistry.register("chat.edit_post_suggestion", bundle: .module, makeLibraries: { context, arguments in
            guard let peerId = Self.peerId(from: arguments) else {
                return nil
            }
            return EditPostSuggestionLoomLibrary.make(context: context, peerId: peerId)
        })
        LoomScreenRegistry.register("chat.fact_check", bundle: .module, makeLibraries: { context, arguments in
            let messageId: MessageId?
            if let native = arguments.native("messageId", as: MessageId.self) {
                messageId = native
            } else if let peerId = Self.peerId(from: arguments),
                      let namespace = arguments.state["namespace"]?.asInt.flatMap(Int32.init(exactly:)),
                      let id = arguments.state["id"]?.asInt.flatMap(Int32.init(exactly:)) {
                messageId = MessageId(peerId: peerId, namespace: namespace, id: id)
            } else {
                messageId = nil
            }
            guard let messageId else { return nil }
            return FactCheckLoomLibrary.make(context: context, messageId: messageId)
        })
        LoomScreenRegistry.register("chat.newcontact", bundle: .module)
        LoomScreenRegistry.register("chat.message.edit-history", bundle: .module) { context, arguments in
            guard let messageId = arguments.native("messageId", as: MessageId.self) else { return nil }
            return MessageEditHistoryLoomLibrary.make(context: context, messageId: messageId)
        }
        for id in ["chat.message.json", "chat.message.media-info", "chat.message.on-device-summary"] {
            LoomScreenRegistry.register(id, bundle: .module) { _, arguments in
                guard let payload = arguments.native("payload", as: MessageInspectorLoomLibrary.Payload.self) else { return nil }
                return MessageInspectorLoomLibrary.make(payload)
            }
        }
        LoomScreenRegistry.register("chat.rich_editor.code_language", bundle: .module)
        LoomScreenRegistry.register("chat.vcard", bundle: .module, makeLibraries: { _, arguments in
            VCardLoomLibrary.make(arguments: arguments)
        })
        LoomScreenRegistry.register("chat.delete_group_messages", bundle: .module, makeLibraries: { _, arguments in
            guard let input = arguments.native("input", as: DeleteGroupMessagesLoomLibrary.Input.self) else {
                return nil
            }
            return DeleteGroupMessagesLoomLibrary.make(context: input)
        })
        LoomScreenRegistry.register("chat.dice.stake", bundle: .module, makeLibraries: { context, arguments in
            guard let chatInteraction = arguments.native("chatInteraction", as: ChatInteraction.self) else {
                return nil
            }
            return DiceStakeLoomLibrary.make(context: context, chatInteraction: chatInteraction)
        })
        if #available(macOS 12, *) {
            LoomScreenRegistry.registerScreen("chat.rich_editor.formula", bundle: .module) { environment, _ in
                let formula = RichTextEditorLoomLibrary.makeFormula()
                return LoomScreenConfiguration(
                    environment: RichTextEditorLoomLibrary.formulaEnvironment(environment),
                    libraries: formula.libraries
                )
            }
        }
    }

    private static func peerId(from arguments: LoomScreenArguments) -> PeerId? {
        arguments.native("peerId", as: PeerId.self)
            ?? arguments.state["peerId"]?.asInt.map { PeerId(Int64($0)) }
            ?? arguments.state["peerId"]?.asString.flatMap(Int64.init).map { PeerId($0) }
    }
}

func openLocationPreview(context: any AccountContextProtocol, map: TelegramMediaMap, peer: Peer?, messageId: MessageId) {
    var native: [String: Any] = [:]
    if let peer {
        native["peer"] = peer
    }
    LoomScreens.open(
        "location.livepreview",
        context: context,
        state: [
            "coordinate": .record(["latitude": .double(map.latitude), "longitude": .double(map.longitude)]),
            "message": .string("\(messageId.peerId.toInt64())_\(messageId.namespace)_\(messageId.id)"),
        ],
        native: native,
        presentation: .modal
    )
}
