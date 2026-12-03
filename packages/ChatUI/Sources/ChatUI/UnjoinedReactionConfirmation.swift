import AppKit
import AlertsUI
import InAppSettings
import Localization
import Postbox
import SwiftSignalKit
import TelegramCore
import TelegramUtils

extension ChatHistoryRowActions {
    static func confirmUnjoinedReactionIfNeeded(message: Message, reaction: MessageReaction.Reaction, isRemoving: Bool, interaction: ChatInteraction, send: @escaping (Message) -> Void) -> Bool {
        let channel = interaction.peer as? TelegramChannel
        let needsConfirmation = UnjoinedReactionConfirmationGate.requiresConfirmation(enabled: ForkChatDiagnosticPreference.confirmReactionsInUnjoinedChats.isEnabled, isUnjoinedChannel: channel.map { $0.participationStatus != .member } ?? false, isRemoving: isRemoving, isStars: reaction == .stars)
        guard needsConfirmation else { return false }
        guard interaction.reactionConfirmationToken == nil else { return true }
        let token = UUID()
        interaction.reactionConfirmationToken = token
        let context = interaction.interactionContext
        let locationPeerId = interaction.chatLocation.peerId
        let threadId = interaction.chatLocation.threadId
        let id = message.id
        let isCurrent = { [weak interaction] in
            guard let interaction else { return false }
            return context.isCurrent && !context.isFrozen && NSApp.isActive && context.window.isVisible && context.window.isKeyWindow && ChatUIHooks.shared.appIsLockedValue() == false && interaction.chatLocation.peerId == locationPeerId && interaction.chatLocation.threadId == threadId && interaction.reactionContextIsVisible(id)
        }
        guard isCurrent() else {
            interaction.reactionConfirmationToken = nil
            return true
        }
        UnjoinedReactionConfirmationGate.perform(requiresConfirmation: true, isCurrent: isCurrent, present: { [weak interaction] confirm in
            verifyAlert(for: context.window, information: L.chat.confirmUnjoinedReaction, ok: L.chat.confirmUnjoinedReactionAction, cancel: L.modal.cancel, successHandler: { [weak interaction] _ in
                guard let interaction, interaction.reactionConfirmationToken == token else { return }
                interaction.reactionConfirmationToken = nil
                confirm()
            }, cancelHandler: { [weak interaction] in
                if interaction?.reactionConfirmationToken == token { interaction?.reactionConfirmationToken = nil }
            }, onDeinit: { [weak interaction] in
                if interaction?.reactionConfirmationToken == token { interaction?.reactionConfirmationToken = nil }
            })
        }, send: { [weak interaction] in
            guard let interaction else { return }
            let cached = getCachedDataView(peerId: locationPeerId, postbox: context.account.postbox)
            let available = context.engine.stickers.availableReactions() |> take(1)
            let updatingMedia = context.account.pendingUpdateMessageManager.updatingMessageMedia
            _ = (combineLatest(interaction.getMessages([id], false), cached, context.sharedContext.activeAccounts, available, updatingMedia)
            |> take(1)
            |> deliverOnMainQueue).startStandalone(next: { [weak interaction] messages, data, accounts, available, updatingMedia in
                guard let interaction, isCurrent(), accounts.primary?.id == context.account.id,
                      let current = messages.first(where: { $0.id == id }),
                      !current.isLocallyDeleted, !current.flags.contains(.Unsent), !current.flags.contains(.Failed),
                      current.activeEphemeralReplacementMessage == nil, current.adAttribute == nil,
                      !current.containsSecretMedia, !ChatMessageEligibility.isUnsupported(current), updatingMedia[id] == nil,
                      let peer = interaction.peer, interaction.presentation.canSendReactions(to: peer) else { return }
                if current.extendedMedia is TelegramMediaAction, !current.flags.contains(.ReactionsArePossible) { return }
                if let story = current.extendedMedia as? TelegramMediaStory, story.isMention { return }
                let reactions = current.effectiveReactions(isTags: false) ?? []
                guard !reactions.contains(where: { $0.value == reaction && $0.isSelected }) else { return }
                let settings: PeerReactionSettings?
                if let channelData = data as? CachedChannelData {
                    settings = channelData.reactionSettings.knownValue
                } else if let groupData = data as? CachedGroupData {
                    settings = groupData.reactionSettings.knownValue
                } else {
                    settings = nil
                }
                let allowed: UnjoinedReactionConfirmationGate.Allowed<MessageReaction.Reaction>
                switch settings?.allowedReactions {
                case .none, .some(.all): allowed = .all
                case let .some(.limited(values)): allowed = .limited(Set(values))
                case .some(.empty): allowed = .empty
                }
                let isBroadcast: Bool
                if let channel = peer as? TelegramChannel, case .broadcast = channel.info {
                    isBroadcast = true
                } else {
                    isBroadcast = false
                }
                guard UnjoinedReactionConfirmationGate.permits(reaction, existing: Set(reactions.map(\.value)), maximum: Int(settings?.maxReactionCount ?? 11), isBroadcast: isBroadcast, available: Set(available?.reactions.map(\.value) ?? []), allowed: allowed) else {
                    interaction.showRestrictionToast(L.chat.sendReactionRestricted)
                    return
                }
                if case .custom = reaction, !context.isPremium {
                    guard let currentChannel = peer as? TelegramChannel, case .broadcast = currentChannel.info else { return }
                }
                send(current)
            })
        })
        return true
    }
}
