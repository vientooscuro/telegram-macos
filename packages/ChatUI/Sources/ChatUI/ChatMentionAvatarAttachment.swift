import ChatModeTypes
import Foundation
import InlineStickerLayer
import LoomCore
import LoomUI
import TelegramCore
import TelegramUtils

enum ChatMentionAvatarAttachment {
    static func apply(to text: inout ChatTextSpans, source: String, entities: [MessageTextEntity], peers: [EnginePeer]) {
        guard text.string == source, !entities.isEmpty else { return }
        let source = source as NSString
        let excluded = entities.compactMap { entity -> NSRange? in
            switch entity.type {
            case .Spoiler, .Code, .Pre, .CustomEmoji: return NSRange(entity.range)
            default: return nil
            }
        }
        var pieces: [ChatTextSpans] = []
        var cursor = 0, lastEnd = 0
        for entity in entities.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
            if pieces.count >= 80 { break }
            guard !entity.range.isEmpty, entity.range.lowerBound >= lastEnd, entity.range.upperBound <= source.length else { continue }
            let mention = NSRange(entity.range)
            guard !excluded.contains(where: { NSIntersectionRange(mention, $0).length > 0 }),
                  source.rangeOfComposedCharacterSequence(at: mention.location).location == mention.location else { continue }
            let item: InlineStickerItem
            let font = text.face(at: mention.location)
            switch entity.type {
            case let .TextMention(id):
                guard let peer = peers.first(where: { $0.id == id }) else { continue }
                item = InlineStickerItem(source: .avatar(peer), mention: source.substring(with: mention))
            case .Mention:
                let name = source.substring(with: mention)
                guard name.hasPrefix("@"), name.count > 1 else { continue }
                let address = String(name.dropFirst()).lowercased()
                if let peer = peers.first(where: {
                    $0.addressName?.lowercased() == address || $0.usernames.contains { $0.flags.contains(.isActive) && $0.username.lowercased() == address }
                }) {
                    item = InlineStickerItem(source: .avatar(peer), mention: address)
                } else {
                    let side = ceil(font.pointSize)
                    let placeholder = cachedAvatarPlaceholder(displayDimensions: CGSize(width: side, height: side), foregroundColor: text.color,
                                                             cornerRadius: side / 2, bubble: false, scale: System.backingScale)
                    item = InlineStickerItem(source: .rendered(placeholder), mention: address)
                }
            default:
                continue
            }
            pieces.append(text.slice(NSRange(location: cursor, length: mention.location - cursor)))
            pieces.append(ChatTextComposer.sticker(item, text: "\u{fffc}", font: font).spans(color: text.color))
            cursor = mention.location
            lastEnd = NSMaxRange(mention)
        }
        guard !pieces.isEmpty else { return }
        pieces.append(text.slice(NSRange(location: cursor, length: source.length - cursor)))
        text = pieces.dropFirst().reduce(pieces[0]) { $0.appending($1) }
    }
}
