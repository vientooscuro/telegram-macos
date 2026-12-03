import XCTest
@testable import Translate

final class TranslationProviderOrderTests: XCTestCase {
    func testFallbackIsOptIn() {
        XCTAssertEqual(TranslationBackend.order(preferred: .deepl, fallback: false, credentials: []), [.deepl])
    }

    func testFallbackPreservesPreferenceAndDoesNotAddProvidersWithoutKeys() {
        XCTAssertEqual(
            TranslationBackend.order(preferred: .google, fallback: true, credentials: [.yandex]),
            [.google, .telegram, .yandex]
        )
    }

    func testFallbackNeverAddsAppleAsAnAlternate() {
        XCTAssertEqual(
            TranslationBackend.order(preferred: .telegram, fallback: true, credentials: [.deepl, .yandex]),
            [.telegram, .google, .deepl, .yandex]
        )
        XCTAssertEqual(
            TranslationBackend.order(preferred: .apple, fallback: true, credentials: []),
            [.apple, .telegram, .google]
        )
    }
}
