import Foundation
import XCTest
@testable import ChatHistoryModel

final class OutgoingTrackingLinksTests: XCTestCase {
    func testOnlyTrackingFieldsAreRemovedWithoutReencodingURL() throws {
        let raw = "😀 https://example.com/a%2fb?UTM_medium=share&query=a%20b&fbclid=123&query=second#my-fragment text"
        let result = try XCTUnwrap(OutgoingTrackingLinks.clean(raw))
        XCTAssertEqual(result.text, "😀 https://example.com/a%2fb?query=a%20b&query=second#my-fragment text")
        let followingText = (raw as NSString).range(of: " text")
        let range = result.project(followingText.location ..< NSMaxRange(followingText))
        XCTAssertEqual((result.text as NSString).substring(with: NSRange(range)), " text")
    }

    func testLeavesSignedAndCodeLinksAlone() {
        let signed = "https://downloads.example.com/file?utm_source=chat&X-Amz-Signature=value"
        XCTAssertNil(OutgoingTrackingLinks.clean(signed))
        let code = "https://example.com/?utm_source=code"
        XCTAssertNil(OutgoingTrackingLinks.clean(code, codeRanges: [0 ..< code.utf16.count]))
    }

    func testSanitizesHiddenTargetButPreservesItsLabelAndRange() throws {
        let raw = "https://label.example.com/?utm_source=label"
        let target = "https://www.youtube.com/watch?si=123&v=abc"
        let range = 0 ..< raw.utf16.count
        let result = try XCTUnwrap(OutgoingTrackingLinks.clean(raw, hiddenLinks: [range: target]))
        XCTAssertEqual(result.text, raw)
        XCTAssertEqual(result.hiddenLinks[range], "https://www.youtube.com/watch?v=abc")
        XCTAssertEqual(result.project(range), range)
    }

    func testRemovesQuestionMarkForAllTrackingQueryAndPreservesFragment() throws {
        let raw = "https://www.example.com/?utm_term=value#debug"
        let result = try XCTUnwrap(OutgoingTrackingLinks.clean(raw))
        XCTAssertEqual(result.text, "https://www.example.com/#debug")
        XCTAssertEqual(result.project(0 ..< raw.utf16.count), 0 ..< result.text.utf16.count)
    }
}
