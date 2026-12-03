import Foundation
import Postbox
import TelegramCore

struct ChatHistoryMessageFilter {
    enum Reason {
        case service
        case regex
        case blocked
    }

    let hidesServiceMessages: Bool
    private let expressions: [NSRegularExpression]
    private let blockedPeerIds: Set<PeerId>
    private let accountPeerId: PeerId?

    init(hidesServiceMessages: Bool, filtersIncomingMessages: Bool, ignoresCase: Bool, patterns: [String], blockedPeerIds: Set<PeerId> = [], accountPeerId: PeerId? = nil) {
        self.blockedPeerIds = blockedPeerIds
        self.accountPeerId = accountPeerId
        self.hidesServiceMessages = hidesServiceMessages
        let options: NSRegularExpression.Options = ignoresCase ? [.caseInsensitive] : []
        if filtersIncomingMessages {
            expressions = patterns.prefix(64).compactMap { pattern in
                guard !pattern.isEmpty, pattern.utf16.count <= 512 else { return nil }
                return try? NSRegularExpression(pattern: pattern, options: options)
            }
        } else {
            expressions = []
        }
    }

    var isActive: Bool {
        return hidesServiceMessages || !expressions.isEmpty || !blockedPeerIds.isEmpty
    }

    func reason(for original: Message) -> Reason? {
        let message = original.withAppliedEphemeralReplacementMessage()
        if let authorId = message.author?.id, authorId != accountPeerId, blockedPeerIds.contains(authorId) { return .blocked }
        if hidesServiceMessages, message.media.contains(where: { media in
            guard let action = media as? TelegramMediaAction else { return false }
            return forkIsHideableServiceAction(action.action)
        }) {
            return .service
        }
        guard !expressions.isEmpty, message.flags.contains(.Incoming) else { return nil }

        var input = Self.prefix(message.text, utf16Limit: 3072)
        input += Self.inlineButtons(in: message)
        input += "\n<type>\(Self.messageType(message))</type>"
        let range = NSRange(input.startIndex..., in: input)
        let deadline = DispatchTime.now() + .milliseconds(10)
        for expression in expressions {
            guard .now() < deadline else { break }
            var matched = false
            expression.enumerateMatches(in: input, options: .reportProgress, range: range) { result, _, stop in
                matched = result != nil
                if matched || .now() >= deadline {
                    stop.pointee = true
                }
            }
            if matched { return .regex }
        }
        return nil
    }

    private static func inlineButtons(in message: Message) -> String {
        let limit = 768
        var result = ""
        var count = 0
        for markup in message.attributes.compactMap({ $0 as? ReplyMarkupMessageAttribute }) {
            for row in markup.rows {
                for button in row.buttons {
                    var content = "\n<button>\(button.title)"
                    switch button.action {
                    case let .url(url), let .urlAuth(url, _):
                        content += "\n\(url)"
                    default:
                        break
                    }
                    content += "</button>"
                    let remaining = limit - count
                    if content.utf16.count >= remaining {
                        return result + prefix(content, utf16Limit: remaining)
                    }
                    result += content
                    count += content.utf16.count
                }
            }
        }
        return result
    }

    private static func prefix(_ text: String, utf16Limit: Int) -> String {
        guard utf16Limit > 0 else { return "" }
        let value = text as NSString
        guard value.length > utf16Limit else { return text }
        let cutoff = value.rangeOfComposedCharacterSequence(at: utf16Limit).location
        return value.substring(to: cutoff)
    }

    private static func messageType(_ message: Message) -> Int {
        for media in message.media {
            switch media {
            case is TelegramMediaImage:
                return 1
            case let file as TelegramMediaFile:
                if file.isVoice { return 2 }
                if file.isInstantVideo { return 5 }
                if file.isVideo { return 3 }
                if file.isAnimated { return 8 }
                if file.isAnimatedSticker { return 15 }
                if file.isSticker { return 13 }
                if file.isMusic { return 14 }
                return 9
            case is TelegramMediaMap:
                return 4
            case is TelegramMediaContact:
                return 12
            case is TelegramMediaPoll:
                return 17
            default:
                break
            }
        }
        return 0
    }
}

struct FilteredChatHistoryWindow {
    enum Direction: Hashable {
        case earlier
        case later
    }

    let hidden: Set<MessageIndex>
    let hiddenService: Set<MessageIndex>

    static func count(from base: Int, hidden: Int) -> Int {
        return min(max(base, 2000), base + 2 * min(hidden, 2000))
    }

    func readIndex(past index: MessageIndex, in window: MessageHistoryView) -> MessageIndex {
        guard !hiddenService.isEmpty, !window.isLoading, let anchor = window.entries.firstIndex(where: { $0.index == index }) else {
            return index
        }
        var result = index
        for entry in window.entries.dropFirst(anchor + 1) {
            let next = entry.index
            guard next.id.peerId == index.id.peerId, next.id.namespace == index.id.namespace,
                  hiddenService.contains(next) else { break }
            result = next
        }
        return result
    }

    func eligibleMentionIds(in window: MessageHistoryView, projected: [MessageIndex], displayed: Set<MessageId>, peerId: PeerId) -> Set<MessageId> {
        guard !hiddenService.isEmpty, !window.isLoading, !window.isAnchorOnlyWhileLoading, !displayed.isEmpty else { return [] }
        let rawIndices = Set(window.entries.map(\.index))
        let visibleCandidates = projected.filter { $0.id.peerId == peerId && $0.id.namespace == Namespaces.Message.Cloud && rawIndices.contains($0) }
        let anchors = visibleCandidates.filter { displayed.contains($0.id) }
        guard let first = anchors.min(), let last = anchors.max() else { return [] }
        let lower = visibleCandidates.lazy.filter { $0 < first }.max() ?? (window.holeEarlier || window.earlierId != nil ? first : nil)
        let upper = visibleCandidates.lazy.filter { $0 > last }.min() ?? (window.holeLater || window.laterId != nil ? last : nil)
        return Set(window.entries.lazy.compactMap { entry in
            let index = entry.index
            guard index.id.peerId == peerId, index.id.namespace == Namespaces.Message.Cloud,
                  lower.map({ $0 < index }) ?? true, upper.map({ index < $0 }) ?? true,
                  hiddenService.contains(index), !entry.message.isLocallyDeleted else { return nil }
            let attributes = entry.message.attributes
            let unreadMention = attributes.contains { attribute in
                (attribute as? ConsumablePersonalMentionMessageAttribute).map { !$0.consumed && !$0.pending } ?? false
            }
            let unreadContent = attributes.contains { ($0 as? ConsumableContentMessageAttribute).map { !$0.consumed } ?? false }
            return unreadMention && !unreadContent ? index.id : nil
        })
    }
}

struct FilteredChatHistoryWalk {
    private struct Step: Hashable {
        let direction: FilteredChatHistoryWindow.Direction
        let index: MessageIndex
    }

    private var direction: FilteredChatHistoryWindow.Direction?
    private var turned = false
    private var visited = Set<Step>()

    mutating func next(earlier: MessageIndex?, later: MessageIndex?) -> (FilteredChatHistoryWindow.Direction, MessageIndex)? {
        guard visited.count < 30 else { return nil }
        let current: FilteredChatHistoryWindow.Direction = direction ?? (later == nil ? .earlier : .later)
        if let index = current == .earlier ? earlier : later,
           visited.insert(Step(direction: current, index: index)).inserted {
            direction = current
            return (current, index)
        }
        guard !turned else { return nil }
        turned = true
        let next: FilteredChatHistoryWindow.Direction = current == .earlier ? .later : .earlier
        guard let index = next == .earlier ? earlier : later,
              visited.insert(Step(direction: next, index: index)).inserted else { return nil }
        direction = next
        return (next, index)
    }
}
