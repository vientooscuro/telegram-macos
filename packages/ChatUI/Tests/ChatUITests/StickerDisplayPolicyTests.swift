import XCTest
@testable import ChatUI

final class StickerDisplayPolicyTests: XCTestCase {
    func testStatusIsHiddenOnlyForDeliveredOrdinaryStickerWithoutReactions() {
        XCTAssertTrue(StickerDisplayPolicy.hidesStatus(enabled: true, isSticker: true, hasReactions: false, isSending: false, isFailed: false))
        XCTAssertFalse(StickerDisplayPolicy.hidesStatus(enabled: false, isSticker: true, hasReactions: false, isSending: false, isFailed: false))
        XCTAssertFalse(StickerDisplayPolicy.hidesStatus(enabled: true, isSticker: false, hasReactions: false, isSending: false, isFailed: false))
        XCTAssertFalse(StickerDisplayPolicy.hidesStatus(enabled: true, isSticker: true, hasReactions: true, isSending: false, isFailed: false))
        XCTAssertFalse(StickerDisplayPolicy.hidesStatus(enabled: true, isSticker: true, hasReactions: false, isSending: true, isFailed: false))
        XCTAssertFalse(StickerDisplayPolicy.hidesStatus(enabled: true, isSticker: true, hasReactions: false, isSending: false, isFailed: true))
    }
}

import AppKit
import ChatHistoryModel
import ChatModeTypes
import Postbox
import TelegramCore
import TelegramTheme
import TGUIKit

extension ChatHistoryMediaModeTests {
    func testStickerSizeChangesLayoutAndEntryIdentityWithoutScalingTextEmoji() throws {
        let context = try sharedCardAccount()
        let peer = user(PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(2)), name: "Friend")
        let interaction = ChatInteraction(chatLocation: .peer(peer.id), context: context, mode: .history)
        let sticker = TelegramMediaFile(fileId: MediaId(namespace: Namespaces.Media.LocalFile, id: 71), partialReference: nil,
            resource: LocalFileMediaResource(fileId: 71), previewRepresentations: [], videoThumbnails: [], immediateThumbnailData: nil,
            mimeType: "image/webp", size: 2048,
            attributes: [.Sticker(displayText: "😀", packReference: nil, maskData: nil), .ImageSize(size: PixelDimensions(width: 512, height: 512))], alternativeRepresentations: [])
        let message = bubbleMessage(flags: [.Incoming], peer: peer, author: peer, media: [sticker])
        func entry(_ message: Message, _ percent: Int) -> ChatHistoryEntry {
            .MessageEntry(message, message.index, true, .bubble, .Full(rank: nil, rankType: .none, header: .normal), nil,
                          .init(stickerSizePercent: percent))
        }
        let smallEntry = entry(message, 50)
        let largeEntry = entry(message, 150)
        XCTAssertNotEqual(smallEntry, largeEntry)
        let small = try XCTUnwrap(ChatCompactStickerItem.make(CGSize(width: 460, height: 0), entry: smallEntry, interaction: interaction, presentation: theme))
        let large = try XCTUnwrap(ChatCompactStickerItem.make(CGSize(width: 460, height: 0), entry: largeEntry, interaction: interaction, presentation: theme))
        _ = small.makeSize(460, oldWidth: 0)
        _ = large.makeSize(460, oldWidth: 0)
        XCTAssertEqual(large.geometry.content.width, small.geometry.content.width * 3, accuracy: 0.5)
        XCTAssertEqual(large.geometry.content.height, small.geometry.content.height * 3, accuracy: 0.5)
        XCTAssertGreaterThan(large.height, small.height)

        let dice = bubbleMessage(id: 72, flags: [.Incoming], peer: peer, author: peer, media: [TelegramMediaDice(emoji: "🎲", value: 3)])
        let smallDice = try XCTUnwrap(ChatCompactStickerItem.make(CGSize(width: 460, height: 0), entry: entry(dice, 50), interaction: interaction, presentation: theme))
        let largeDice = try XCTUnwrap(ChatCompactStickerItem.make(CGSize(width: 460, height: 0), entry: entry(dice, 150), interaction: interaction, presentation: theme))
        _ = smallDice.makeSize(460, oldWidth: 0)
        _ = largeDice.makeSize(460, oldWidth: 0)
        XCTAssertEqual(smallDice.geometry.content.size, CGSize(width: 64, height: 64))
        XCTAssertEqual(largeDice.geometry.content.size, CGSize(width: 192, height: 192))

        let base = bubbleMessage(id: 73, flags: [.Incoming], peer: peer, author: peer, media: [])
        let emoji = Message(stableId: base.stableId, stableVersion: 0, id: base.id, globallyUniqueId: nil, groupingKey: nil, groupInfo: nil,
            threadId: nil, timestamp: base.timestamp, flags: base.flags, tags: [], globalTags: [], localTags: [], customTags: [],
            forwardInfo: nil, author: peer, text: "😀", attributes: [], media: [], peers: base.peers, associatedMessages: SimpleDictionary(),
            associatedMessageIds: [], associatedMedia: [:], associatedThreadInfo: nil, associatedStories: [:])
        let smallEmoji = try XCTUnwrap(ChatCompactStickerItem.make(CGSize(width: 460, height: 0), entry: entry(emoji, 50), interaction: interaction, presentation: theme))
        let largeEmoji = try XCTUnwrap(ChatCompactStickerItem.make(CGSize(width: 460, height: 0), entry: entry(emoji, 150), interaction: interaction, presentation: theme))
        _ = smallEmoji.makeSize(460, oldWidth: 0)
        _ = largeEmoji.makeSize(460, oldWidth: 0)
        XCTAssertEqual(smallEmoji.geometry.content.size, largeEmoji.geometry.content.size)
    }
}
