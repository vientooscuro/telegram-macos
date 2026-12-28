import ChatCore
import ChatModeTypes
import ChatPermissions
import PlatformServices
import InputDataUI
import LoomCore
import LoomTelegram
import Postbox
import SwiftSignalKit
import TelegramCore
import LoomUI

final class MessageInspectorLoomLibrary: LoomBoundLibrary {
    private let payload: Payload
    init?(_ arguments: LoomScreenArguments) {
        guard let payload: Payload = arguments.native("payload") else { return nil }
        self.payload = payload
    }
    struct Payload {
        let text: String
        let canCopy: () -> Bool
    }

    func bind(_ screen: inout LoomScreenConfiguration) {
        let payload = self.payload
        let libraries = LoomLibraries([LoomTelegramLibraries.messageInspector])
        libraries.implementSource("messageInspector.state") { _, _, update in
            update(.record(["text": .string(payload.text), "canCopy": .bool(payload.canCopy())]))
            return {}
        }
        libraries.implementAction("messageInspector.copy") { _, _ in
            guard payload.canCopy() else { return }
            Platform.current.pasteboard.copy(payload.text)
        }
        screen.libraries = libraries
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
        _ = withLoomSpinner(MessageMediaInfo.report(for: media, resources: context.engine.resources), progress: LoomSpinnerBinding.current, window: context.window).startStandalone(next: { [weak interaction] text in
            guard let text, let context = interaction?.interactionContext, context.isCurrent else { return }
            let payload = Payload(text: text, canCopy: { false })
            LoomScreens.open("chat.message.media-info", context: context, native: ["payload": payload], presentation: .modal)
        })
    }
}
