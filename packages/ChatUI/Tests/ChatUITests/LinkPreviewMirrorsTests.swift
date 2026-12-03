import XCTest
@testable import ChatUI

final class LinkPreviewMirrorsTests: XCTestCase {
    func testSupportedLinksUseMirrorsWithoutChangingOriginal() {
        let originals = ["https://x.com/a/status/1?token=secret#part", "https://www.instagram.com/reel/abc?source=x", "https://vm.tiktok.com/id", "https://www.reddit.com/r/test", "https://bsky.app/profile/a", "https://www.pixiv.net/artworks/1"]
        let requests = LinkPreviewMirrors.requests(originals, enabled: true, secretChat: false)
        XCTAssertEqual(requests, ["https://fixupx.com/a/status/1", "https://ddinstagram.com/reel/abc", "https://vm.vxtiktok.com/id", "https://www.vxreddit.com/r/test", "https://fxbsky.app/profile/a", "https://www.phixiv.net/artworks/1"])
        XCTAssertEqual(originals[0], "https://x.com/a/status/1?token=secret#part")
    }

    func testOnlySafeExactHostsAreRewritten() {
        let urls = ["https://x.com.evil.test/a", "https://user:password@x.com/a", "https://x.com:443/a", "ftp://x.com/a", "https://example.org/a"]
        XCTAssertEqual(LinkPreviewMirrors.requests(urls, enabled: true, secretChat: false), urls)
        XCTAssertEqual(LinkPreviewMirrors.requests(["twitter.com/example"], enabled: true, secretChat: false), ["https://fxtwitter.com/example"])
    }

    func testDisabledSecretAndCollidingRequestsPreserveOriginals() {
        let originals = ["https://x.com/a?q=1", "https://x.com/a?q=2"]
        XCTAssertEqual(LinkPreviewMirrors.requests(originals, enabled: true, secretChat: false), originals)
        XCTAssertEqual(LinkPreviewMirrors.requests(originals, enabled: false, secretChat: false), originals)
        XCTAssertEqual(LinkPreviewMirrors.requests(originals, enabled: true, secretChat: true), originals)
    }
}
