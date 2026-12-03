import XCTest
@testable import ChatUI

final class ReplyDecorationPolicyTests: XCTestCase {
    func testStickerOptionsDoNotAffectNormalReplies() {
        let policy = ReplyDecorationPolicy(hideStickerColors: true, hideStickerEmoji: true, hideStickerBackground: true, hidePremiumEmoji: false, disableColoredReplies: false)
        let normal = policy.options(isSticker: false)
        XCTAssertTrue(normal.colors && normal.emoji && normal.background)
        let sticker = policy.options(isSticker: true)
        XCTAssertFalse(sticker.colors || sticker.emoji || sticker.background)
    }

    func testGlobalOptionsApplyToBothKinds() {
        let policy = ReplyDecorationPolicy(hideStickerColors: false, hideStickerEmoji: false, hideStickerBackground: false, hidePremiumEmoji: true, disableColoredReplies: true)
        for isSticker in [false, true] {
            let result = policy.options(isSticker: isSticker)
            XCTAssertFalse(result.colors || result.emoji)
            XCTAssertTrue(result.background)
        }
    }
}
