import Cocoa
import InAppSettings
import TelegramUtils
import DateUtils
import Localization
import Postbox
import TelegramCore
import TelegramTheme
import TelegramContext
import TGUIKit

extension ChatCompactChrome {
    struct Edit {
        let label: ChatHostSelectableText?
        let frame: CGRect?
        let lead: CGFloat
        let fullDateSuffix: String
    }

    static func supportsEdit(_ message: Message, interaction: ChatInteraction) -> Bool {
        true
    }

    static func edit(_ message: Message, interaction: ChatInteraction, presentation: TelegramPresentationTheme, isIncoming: Bool, lead: CGFloat, isList: Bool = false,
                     color: NSColor? = nil, group: [Message] = []) -> Edit?? {
        guard let attribute = group.compactMap(\.editedAttribute).min(by: { $0.date < $1.date }) ?? message.editedAttribute else { return .some(nil) }
        guard supportsEdit(message, interaction: interaction) else { return nil }
        let context = interaction.interactionContext
        let suffix = " (\(DateSelectorUtil.chatFullDateFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(attribute.date)))))"
        let visible = !attribute.isHidden && !interaction.isLogInteraction && !message.isScheduledMessage && message.id.peerId != context.peerId
        guard visible else { return Edit(label: nil, frame: nil, lead: lead, fullDateSuffix: suffix) }
        let marker = MessageMarkerPreferences.current.edited
        guard let labelText = MessageMarkerRendering.edited(marker, fallback: L.chat.messageEdited, primary: primaryEdit(message, interaction: interaction, group: group)?.label, deleted: message.isLocallyDeleted || group.contains(where: \.isLocallyDeleted)) else { return Edit(label: nil, frame: nil, lead: lead, fullDateSuffix: suffix) }
        let string = NSAttributedString.initialize(string: labelText, color: color ?? (isList ? presentation.colors.grayText : presentation.chat.grayText(isIncoming, true)), font: isList ? .normal(.short) : .normal(.small))
        guard let label = line(string, interactions: TextViewInteractions()) else { return nil }
        var rect = NSMakeSize(.greatestFiniteMagnitude, ChatCompactRowGeometry.rightHeight).bounds.focus(label.layoutSize)
        rect.origin.x = lead + 2
        return Edit(label: label, frame: rect, lead: rect.maxX, fullDateSuffix: suffix)
    }

    static func primaryEdit(_ message: Message, interaction: ChatInteraction, group: [Message] = []) -> (label: String, time: String)? {
        let context = interaction.interactionContext
        guard let attribute = group.compactMap(\.editedAttribute).min(by: { $0.date < $1.date }) ?? message.editedAttribute,
              !attribute.isHidden, !interaction.isLogInteraction, !message.isScheduledMessage, message.id.peerId != context.peerId,
              primaryEditedDate(context) else { return nil }
        let date = Date(timeIntervalSince1970: TimeInterval(attribute.date))
        if Calendar.current.isDateInToday(date) {
            return (L.chatRow.edited("\(L.time.today) \(L.time.at)"), timestampClock(date))
        } else if Calendar.current.isDateInYesterday(date) {
            return (L.chatRow.edited("\(L.time.yesterday) \(L.time.at)"), timestampClock(date))
        }
        return (L.chat.messageEdited, DateUtils.string(forLastSeen: attribute.date))
    }

    private static func primaryEditedDate(_ context: any AccountContextProtocol) -> Bool {
        #if LOOM_BENCH
        if ProcessInfo.processInfo.environment["SCREENLAB_PRIMARY_EDITED_DATE"] == "1" { return true }
        #endif
        return context.appConfiguration.getBoolValue("message_primary_edited_date", orElse: false)
    }

    static func stampTime(_ message: Message, group: [Message] = [], interaction: ChatInteraction, date: Date) -> String {
        if message.timestamp == scheduleWhenOnlineTimestamp { return L.chat.dateScheduledUntilOnline }
        let time = primaryTimestamp(message, interaction: interaction, group: group)
            ?? ChatCompactTextItem.repeatPrefix(message) + (interaction.mode == .scheduled ? botPrefix(message) : "") + timestampClock(date)
        return annotatedStamp(message, time: time, group: group)
    }

    static func primaryTimestamp(_ message: Message, interaction: ChatInteraction, group: [Message] = []) -> String? {
        guard let primary = primaryEdit(message, interaction: interaction, group: group) else { return nil }
        return MessageMarkerRendering.primaryTimestamp(label: primary.label, time: primary.time, deleted: message.isLocallyDeleted || group.contains(where: \.isLocallyDeleted))
    }

    private static let messageSecondsFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = DateSelectorUtil.chatDateFormatter.locale
        formatter.timeStyle = .medium
        formatter.dateStyle = .none
        formatter.timeZone = DateSelectorUtil.chatDateFormatter.timeZone
        return formatter
    }()

    static func timestampClock(_ date: Date) -> String {
        let formatter = ForkChatDiagnosticPreference.showMessageSeconds.isEnabled ? messageSecondsFormatter : DateSelectorUtil.chatDateFormatter
        return formatter.string(from: date)
    }

    static func annotatedStamp(_ message: Message, time: String, group: [Message] = []) -> String {
        let dialog = message.peers[message.id.peerId]
        let isGroupOrChannel = dialog is TelegramGroup || dialog is TelegramChannel
        let showID = ForkChatDiagnosticPreference.showMessageId.isEnabled && message.id.namespace == Namespaces.Message.Cloud && isGroupOrChannel
        let timestamp: String
        if ForkChatDiagnosticPreference.showChannelForwardCount.isEnabled,
           let channel = dialog as? TelegramChannel, case .broadcast = channel.info,
           let count = message.attributes.lazy.compactMap({ ($0 as? ForwardCountMessageAttribute)?.count }).first,
           count > 0 {
            let value = Int(count)
            timestamp = "↗ " + ForkChatDiagnosticPreference.count(value, abbreviated: value.prettyNumber) + " " + time
        } else {
            timestamp = time
        }
        return markingDeletedMessage(message, time: showID ? "#\(message.id.id) " + timestamp : timestamp, group: group)
    }

    static func markingDeletedMessage(_ message: Message, time: String, group: [Message] = []) -> String {
        if message.isLocallyDeleted || group.contains(where: \.isLocallyDeleted) {
            let marker = MessageMarkerPreferences.current.deleted
            return MessageMarkerRendering.deleted(marker) + " " + time
        }
        return time
    }

    static func supportsEdit(_ messages: [Message], interaction: ChatInteraction) -> Bool {
        messages.allSatisfy { supportsEdit($0, interaction: interaction) }
    }

    static func addEdit(_ edit: Edit, stamp: CGRect) -> ChatLoomTextBubble.Text?? {
        guard let label = edit.label, let rect = edit.frame else { return .some(nil) }
        let origin = rect.offsetBy(dx: stamp.minX, dy: stamp.minY)
        guard ChatLoomTextBubble.valid(origin) else { return nil }
        return ChatLoomTextBubble.Text(label, drawingSize: label.host.size, origin: origin.origin)
    }
}
