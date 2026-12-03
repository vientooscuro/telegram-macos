import AppKit
import InputDataUI
import LoomCore
import LoomTelegram
import MessageUtils
import Postbox
import SwiftSignalKit
import TelegramCore
import TGUIKit

enum MessageInspectorLoomLibrary {
    struct Payload {
        let text: String
        let canCopy: () -> Bool
    }

    static func make(_ payload: Payload) -> LoomLibraries {
        let libraries = LoomLibraries([LoomTelegramLibraries.messageInspector])
        libraries.implementSource("messageInspector.state") { _, _, update in
            update(.record(["text": .string(payload.text), "canCopy": .bool(payload.canCopy())]))
            return {}
        }
        libraries.implementAction("messageInspector.copy") { _, _ in
            guard payload.canCopy() else { return }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(payload.text, forType: .string)
        }
        return libraries
    }

    static func openJSON(_ message: Message, interaction: ChatInteraction) {
        let context = interaction.interactionContext
        guard context.isCurrent else { return }
        let payload = Payload(text: messageInspectorJSON(message), canCopy: { [weak interaction] in
            guard let interaction, interaction.interactionContext.isCurrent, !message.containsSecretMedia else { return false }
            return ForkCopyProtectionBypass.enabled || !message.isCopyProtected(cachedData: interaction.presentation.cachedData)
        })
        LoomScreens.open("chat.message.json", context: context, native: ["payload": payload], presentation: .modal)
    }

    static func openMediaInfo(_ media: Media, interaction: ChatInteraction) {
        let context = interaction.interactionContext
        guard context.isCurrent else { return }
        _ = showModalProgress(signal: MessageMediaInfo.report(for: media, resources: context.engine.resources), for: context.window).startStandalone(next: { [weak interaction] text in
            guard let text, let context = interaction?.interactionContext, context.isCurrent else { return }
            let payload = Payload(text: text, canCopy: { false })
            LoomScreens.open("chat.message.media-info", context: context, native: ["payload": payload], presentation: .modal)
        })
    }
}
