import ChatCore
import InAppSettings
import TelegramUtils
import Strings
import Foundation; import FoundationUtils
import Postbox
import TelegramCore
import TelegramContext
import LoomCore
import InputView
import ChatModeTypes

extension ChatCompactChrome {
    struct Edit {
        let label: ChatHostSelectableText?
        let date: Int32
    }

    static func edit(_ messages: [Message], interaction: ChatInteraction, look: ChatHistoryStatus.Look) -> Edit? {
        guard let message = messages.first, let attribute = messages.compactMap(\.editedAttribute).min(by: { $0.date < $1.date }) else { return nil }
        let title = ChatMessageFullDate.document.value("edit", [editFacts(attribute, message: message, interaction: interaction, deleted: messages.contains(where: \.isLocallyDeleted))], slot: "text")?.asString
        return Edit(label: title.flatMap { line(ChatTextSpans($0, color: look.ink, font: look.font), interactions: TextViewInteractions()) }, date: attribute.date)
    }

    private static let secondsFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = DateSelectorUtil.chatDateFormatter.locale
        formatter.timeStyle = .medium
        formatter.timeZone = DateSelectorUtil.chatDateFormatter.timeZone
        return formatter
    }()

    private static func timestampClock(_ date: Date) -> String {
        (ForkChatDiagnosticPreference.showMessageSeconds.isEnabled ? secondsFormatter : DateSelectorUtil.chatDateFormatter).string(from: date)
    }

    private static func editFacts(_ attribute: EditedMessageAttribute, message: Message, interaction: ChatInteraction, deleted: Bool) -> Value {
        let context = interaction.interactionContext
        let date = ChatCompactEditClock.date(editedAt: attribute.date, timeDifference: context.timeDifference)
        let primary = context.appConfiguration.getBoolValue("message_primary_edited_date", orElse: false)
        return ["deleted": .bool(deleted), "marker": .string(MessageMarkerPreferences.current.edited),
                "hidden": .bool(attribute.isHidden), "log": .bool(interaction.isLogInteraction), "scheduled": .bool(message.isScheduledMessage),
                "saved": .bool(message.id.peerId == context.peerId), "primary": .bool(primary), "clock": primary ? .string(timestampClock(date)) : .null,
                "today": .bool(Calendar.current.isDateInToday(date)), "yesterday": .bool(Calendar.current.isDateInYesterday(date)),
                "lastSeen": primary ? .string(DateUtils.string(forLastSeen: ChatCompactEditClock.second(editedAt: attribute.date, timeDifference: context.timeDifference))) : .null]
    }

    static func stampTime(_ message: Message, group: [Message] = [], interaction: ChatInteraction, date: Date, text: Bool = false, sticker: Bool = false) -> String {
        let edit = group.compactMap(\.editedAttribute).min(by: { $0.date < $1.date }) ?? message.editedAttribute
        let bot = ForkChatDiagnosticPreference.hideViaBot.isEnabled ? nil : message.inlineBotAttribute.flatMap { attribute in attribute.peerId.flatMap { message.peers[$0].map { attribute.title ?? $0.displayTitle } } }
        let clock = timestampClock(date)
        let deleted = message.isLocallyDeleted || group.contains(where: \.isLocallyDeleted)
        let dialog = message.peers[message.id.peerId]
        let showID = ForkChatDiagnosticPreference.showMessageId.isEnabled && message.id.namespace == Namespaces.Message.Cloud && (dialog is TelegramGroup || dialog is TelegramChannel)
        var shares: Value = .null
        if ForkChatDiagnosticPreference.showChannelForwardCount.isEnabled, let channel = dialog as? TelegramChannel, case .broadcast = channel.info,
           let count = message.attributes.lazy.compactMap({ ($0 as? ForwardCountMessageAttribute)?.count }).first, count > 0 {
            shares = .string(ForkChatDiagnosticPreference.count(count, abbreviated: count.prettyNumber))
        }
        let facts: Value = ["clock": .string(clock), "untilOnline": .bool(message.timestamp == scheduleWhenOnlineTimestamp),
                            "deletedMark": deleted ? .string(MessageMarkerRendering.deleted(MessageMarkerPreferences.current.deleted)) : .null,
                            "messageId": showID ? .int(Int(message.id.id)) : .null, "shares": shares,
                            "text": .bool(text), "sticker": .bool(sticker), "scheduled": .bool(interaction.mode == .scheduled),
                            "queued": .bool(text && message.attributes.contains { $0 is ChatQueuedMessageAttribute }),
                            "period": message.scheduleRepeatPeriod.map { .int(Int($0)) } ?? .null, "bot": bot.map(Value.string) ?? .null,
                            "edit": edit.map { editFacts($0, message: message, interaction: interaction, deleted: deleted) } ?? .null]
        return ChatMessageFullDate.document.value("stamp", [facts], slot: "text")?.asString ?? clock
    }
}
