import Cocoa
import CoreText
import InputView
import ImageDecodeXPC
import Postbox
import SwiftSignalKit
import TelegramContext
import TelegramCore
import TelegramTheme
import TelegramUtils
import TGUIKit

final class ChatMentionAvatarAttachment: NSObject {
    let peer: EnginePeer?
    let username: String?
    let avatarSize: CGFloat
    let height: CGFloat
    let width: CGFloat
    let sourceID = UUID().uuidString
    private let glyph: CTLine
    private let glyphWidth: CGFloat
    private let descent: CGFloat
    private let isRTL: Bool

    init(peer: EnginePeer?, username: String?, glyph: NSAttributedString, font: NSFont) {
        self.peer = peer
        self.username = username
        self.avatarSize = ceil(font.pointSize)
        let line = CTLineCreateWithAttributedString(glyph)
        self.glyph = line
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        self.glyphWidth = ceil(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        self.height = max(avatarSize, ceil(ascent + descent))
        self.width = avatarSize + 3 + glyphWidth
        self.descent = floor((height - ascent - descent) / 2) + descent
        self.isRTL = (CTLineGetGlyphRuns(line) as! [CTRun]).first.map { CTRunGetStatus($0).contains(.rightToLeft) } ?? false
    }

    static func apply(to text: NSMutableAttributedString, source: String, entities: [MessageTextEntity], peers: [EnginePeer]) {
        guard text.string == source, !entities.isEmpty else { return }
        let source = source as NSString
        let excluded = entities.compactMap { entity -> NSRange? in
            switch entity.type {
            case .Spoiler, .Code, .Pre, .CustomEmoji: return NSRange(entity.range)
            default: return nil
            }
        }
        var added = 0
        for entity in entities {
            guard added < 40, !entity.range.isEmpty, entity.range.lowerBound >= 0, entity.range.upperBound <= source.length else { continue }
            let mention = NSRange(entity.range)
            guard !excluded.contains(where: { NSIntersectionRange(mention, $0).length > 0 }) else { continue }
            let peer: EnginePeer?
            let username: String?
            switch entity.type {
            case let .TextMention(peerId):
                guard let resolved = peers.first(where: { $0.id == peerId }) else { continue }
                peer = resolved
                username = nil
            case .Mention:
                let name = source.substring(with: mention)
                guard name.hasPrefix("@"), name.count > 1 else { continue }
                let address = String(name.dropFirst()).lowercased()
                peer = peers.first {
                    $0.addressName?.lowercased() == address
                        || $0.usernames.contains { $0.flags.contains(.isActive) && $0.username.lowercased() == address }
                }
                username = address
            default:
                continue
            }
            let range = source.rangeOfComposedCharacterSequence(at: mention.location)
            guard range.location == mention.location, NSMaxRange(range) <= NSMaxRange(mention),
                  text.attribute(TextInputAttributes.embedded, at: range.location, effectiveRange: nil) == nil,
                  let font = text.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont else { continue }
            let attachment = ChatMentionAvatarAttachment(peer: peer, username: username, glyph: text.attributedSubstring(from: range), font: font)
            var callbacks = CTRunDelegateCallbacks(version: kCTRunDelegateCurrentVersion, dealloc: {
                Unmanaged<ChatMentionAvatarAttachment>.fromOpaque($0).release()
            }, getAscent: {
                let attachment = Unmanaged<ChatMentionAvatarAttachment>.fromOpaque($0).takeUnretainedValue()
                return attachment.height - attachment.descent
            }, getDescent: {
                Unmanaged<ChatMentionAvatarAttachment>.fromOpaque($0).takeUnretainedValue().descent
            }, getWidth: {
                Unmanaged<ChatMentionAvatarAttachment>.fromOpaque($0).takeUnretainedValue().width
            })
            let retained = Unmanaged.passRetained(attachment)
            guard let delegate = CTRunDelegateCreate(&callbacks, retained.toOpaque()) else {
                retained.release()
                continue
            }
            text.addAttribute(NSAttributedString.Key(kCTRunDelegateAttributeName as String), value: delegate, range: range)
            text.addAttribute(TextInputAttributes.embedded, value: attachment, range: range)
            text.addAttribute(TGUIKitAccessibility.preservesEmbeddedTextAttribute, value: true, range: range)
            added += 1
        }
    }

    func image(context: any AccountContextProtocol, size: CGSize, scale: CGFloat) -> Signal<CGImage?, NoError> {
        let photoSize = NSSize(width: avatarSize, height: avatarSize)
        let placeholderColor = theme.colors.grayText
        let fallback: Signal<EnginePeer?, NoError> = .single(nil)
        let peers: Signal<EnginePeer?, NoError>
        if let peer {
            peers = .single(peer)
        } else if let username {
            peers = fallback |> then(context.engine.peers.resolvePeerByName(name: username, referrer: nil) |> mapToSignal { result in
                if case let .result(peer?) = result { return .single(Optional(peer)) }
                return .complete()
            })
        } else {
            peers = fallback
        }
        let account = context.account
        return peers |> mapToSignal { peer -> Signal<CGImage?, NoError> in
            guard let peer else {
                return .single(generateAvatarPlaceholder(foregroundColor: placeholderColor, size: photoSize))
            }
            let value = peer._asPeer()
            let photo: PeerPhoto = .peer(value, value.smallProfileImage, value.namePeerColor, peer.displayLetters, nil, nil)
            return peerAvatarImage(account: account, photo: photo, displayDimensions: photoSize, scale: scale,
                                   font: .avatar(photoSize.height / 3 + 3), genCap: true, synchronousLoad: false) |> map { $0.0 }
        } |> deliverOn(Queue(queue: ImageDecodeClient.synchronousQueue)) |> map { [self] avatar in
            generateImage(size, contextGenerator: { size, graphics in
                graphics.clear(CGRect(origin: .zero, size: size))
                let avatarX = isRTL ? size.width - avatarSize : 0
                if let avatar {
                    graphics.draw(avatar, in: CGRect(x: avatarX, y: (size.height - avatarSize) / 2, width: avatarSize, height: avatarSize))
                }
                graphics.textPosition = CGPoint(x: isRTL ? 0 : avatarSize + 3, y: descent)
                CTLineDraw(glyph, graphics)
            }, scale: scale)
        }
    }
}
