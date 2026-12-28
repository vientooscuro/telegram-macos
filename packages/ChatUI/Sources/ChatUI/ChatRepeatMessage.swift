import AppAnalytics
import ChatModeTypes
import ChatPermissions
import ChatCore
import TelegramContext
import Postbox
import SwiftSignalKit
import TelegramCore
import TelegramUtils

enum ChatRepeatMessageMode: Equatable {
    case repeatMessage
    case withoutQuote
    case withoutAuthor
}

enum ChatRepeatMessage {
    static func prepare(_ sources: [Message], destination: PeerId, threadId: Int64?, mode: ChatRepeatMessageMode, albumKey: Int64) -> [EnqueueMessage]? {
        guard let first = sources.first else { return nil }
        if sources.count == 1 {
            return prepare(first, destination: destination, threadId: threadId, mode: mode, groupingKey: nil).map { [$0] }
        }
        guard let group = first.groupingKey, sources.allSatisfy({ $0.groupingKey == group }),
              Set(sources.map(\.id)).count == sources.count else { return nil }
        let messages = sources.compactMap { prepare($0, destination: destination, threadId: threadId, mode: mode, groupingKey: albumKey) }
        guard messages.count == sources.count else { return nil }
        let forwardCount = messages.reduce(into: 0) { count, message in
            if case .forward = message { count += 1 }
        }
        guard forwardCount == 0 || forwardCount == messages.count else { return nil }
        return messages
    }

    private static func prepare(_ source: Message, destination: PeerId, threadId: Int64?, mode: ChatRepeatMessageMode, groupingKey: Int64?) -> EnqueueMessage? {
        guard source.id.peerId == destination, destination.namespace != Namespaces.Peer.SecretChat,
              source.id.namespace == Namespaces.Message.Cloud, !source.flags.isSending, !source.flags.contains(.Failed),
              !source.hasServerCopyProtection(), !source.isLocallyDeleted, source.minAutoremoveOrClearTimeout == nil,
              groupingKey != nil || (source.groupInfo == nil && source.groupingKey == nil),
              !source.media.contains(where: { $0 is TelegramMediaAction || $0 is TelegramMediaExpiredContent }) else { return nil }
        if mode == .withoutAuthor || (mode == .repeatMessage && source.forwardInfo != nil) {
            return .forward(source: source.id, threadId: threadId, grouping: groupingKey == nil ? .none : .auto,
                            attributes: [ForwardOptionsMessageAttribute(hideNames: mode == .withoutAuthor, hideCaptions: false)], correlationId: nil)
        }
        var mediaReference: AnyMediaReference?
        for media in source.media {
            if media is TelegramMediaWebpage { continue }
            guard mediaReference == nil, media is TelegramMediaImage || media is TelegramMediaFile else { return nil }
            mediaReference = .standalone(media: media)
        }
        let attributes = source.attributes.filter { $0 is TextEntitiesMessageAttribute || $0 is RichTextMessageAttribute || $0 is InvertMediaMessageAttribute }
        guard !source.text.isEmpty || mediaReference != nil || attributes.contains(where: { $0 is RichTextMessageAttribute }) else { return nil }
        return .message(text: source.text, attributes: attributes, inlineStickers: source.associatedMedia, mediaReference: mediaReference,
                        threadId: threadId, replyToMessageId: nil, replyToStoryId: nil, localGroupingKey: groupingKey,
                        correlationId: nil, bubbleUpEmojiOrStickersets: [])
    }

    static func canSend(_ messages: [Message], in interaction: ChatInteraction) -> Bool {
        let context = interaction.interactionContext
        let presentation = interaction.presentation
        guard context.isCurrent, !context.isFrozen, !interaction.isLogInteraction,
              presentation.slowMode == nil, presentation.isBlocked != true, !presentation.isNotAccessible,
              let peer = interaction.peer else { return false }
        switch interaction.mode {
        case .history, .thread, .pinned: break
        default: return false
        }
        return messages.allSatisfy { message in
            !message.isCopyProtected(cachedData: presentation.cachedData)
                && peer.canSendMessage(interaction.mode.isThreadMode || interaction.mode.isTopicMode, media: message.media.first,
                                       threadData: presentation.threadInfo, cachedData: presentation.cachedData)
        }
    }

    static func send(_ messageIds: [MessageId], mode: ChatRepeatMessageMode, interaction: ChatInteraction) {
        let location = interaction.chatLocation
        guard let first = messageIds.first, messageIds.allSatisfy({ $0.peerId == location.peerId }) else { return }
        let context = interaction.interactionContext
        let expectedPrice = interaction.presentation.sendPaidMessageStars
        let action = interaction.captureDeferredSendAction()
        let origin = interaction.captureAnalyticsContext(sourcePeerId: location.peerId).restricting(peerId: location.peerId)
        let sourceMessages = context.account.postbox.transaction { transaction -> [Message]? in
            let messages = messageIds.compactMap { transaction.getMessage($0) }
            guard messages.count == messageIds.count else { return nil }
            if messages.count > 1 {
                guard let group = transaction.getMessageGroup(first), Set(group.map(\.id)) == Set(messageIds) else { return nil }
            }
            return messages.sorted { $0.index < $1.index }
        }
        let eligible: ([Message]) -> Bool = { [weak interaction] messages in
            guard let interaction, action.isAvailable, interaction.chatLocation == location,
                  interaction.presentation.sendPaidMessageStars == expectedPrice else { return false }
            return canSend(messages, in: interaction)
        }
        _ = (sourceMessages |> deliverOnMainQueue).startStandalone(next: { [weak interaction] messages in
            guard let interaction, let messages, eligible(messages),
                  prepare(messages, destination: location.peerId, threadId: location.threadId, mode: mode, albumKey: 1) != nil else { return }
            confirmChatPaidMessages(interaction, count: messageIds.count, analyticsContext: origin, invoke: { [weak interaction] in
                guard let interaction, eligible(messages) else { return }
                _ = (sourceMessages |> deliverOnMainQueue).startStandalone(next: { [weak interaction] messages in
                    guard let interaction, let messages, eligible(messages),
                          let outgoing = prepare(messages, destination: location.peerId, threadId: location.threadId, mode: mode, albumKey: .random(in: Int64.min ... Int64.max)),
                          action.takeIfCurrent() else { return }
                    let committed = outgoing.map { message in
                        message.withUpdatedAttributes { attributes in
                            var updated = attributes
                            if let expectedPrice { updated.append(PaidStarsMessageAttribute(stars: expectedPrice, postponeSending: false)) }
                            if let sendAs = interaction.presentation.currentSendAsPeerId { updated.append(SendAsMessageAttribute(peerId: sendAs)) }
                            return updated
                        }
                    }
                    interaction.readOnGhostInteraction()
                    _ = origin.preservingPresentation(enqueueMessages(account: context.account, peerId: location.peerId, messages: committed)).startStandalone()
                })
            })
        })
    }
}
