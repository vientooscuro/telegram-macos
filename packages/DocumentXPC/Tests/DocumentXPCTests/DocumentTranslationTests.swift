import Foundation
import XCTest
@testable import DocumentServer
import DocumentXPC

final class DocumentTranslationTests: XCTestCase {
    func testGoogleJoinsTranslatedSegmentsInOrder() {
        let data = Data("[[[\"Hello \",\"Привет \"],[\"everyone\",\"всем\"]],null,\"ru\"]".utf8)
        XCTAssertEqual(
            DocumentTranslationParser.parse(data, kind: .googleTranslation).flatMap {
                DocumentWire.decode(DocumentTranslationResult.self, data: $0)
            }?.texts,
            ["Hello everyone"]
        )
    }

    func testBatchProvidersKeepTheOriginalOrder() {
        let data = Data("{\"translations\":[{\"text\":\"First\"},{\"text\":\"Second\"}]}".utf8)
        for provider in [DocumentNativeKind.deeplTranslation, .yandexTranslation] {
            let output = DocumentTranslationParser.parse(data, kind: provider).flatMap {
                DocumentWire.decode(DocumentTranslationResult.self, data: $0)
            }
            XCTAssertEqual(output?.texts, ["First", "Second"])
        }
    }

    func testRejectsOversizedAndMalformedProviderPayloads() {
        let oversized = Data(repeating: 0, count: DocumentTranslationResult.maximumInputBytes + 1)
        XCTAssertNil(DocumentTranslationParser.parse(oversized, kind: .deeplTranslation))
        XCTAssertNil(DocumentTranslationParser.parse(Data("{\"translations\":[{\"value\":\"missing\"}]}".utf8), kind: .deeplTranslation))
    }
}
