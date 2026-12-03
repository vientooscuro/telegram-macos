import DocumentServer
import DocumentXPC
import Foundation
import XCTest

final class DocumentStickerIndexTests: XCTestCase {
    func testReadsIOSIndexWithAnnotationAndVector() throws {
        let reply = try XCTUnwrap(parse(row: 0, vectors: vector(1)))
        let decoded = try XCTUnwrap(DocumentWire.decode(DocumentStickerIndex.self, data: reply))
        XCTAssertTrue(decoded.isValid)
        XCTAssertEqual(decoded.records.first?.fileId.id, 17)
        XCTAssertEqual(decoded.records.first?.captionPrimary, "Спящий кот")
        XCTAssertEqual(decoded.records.first?.tags, ["кот", "сон", "усталость"])
        XCTAssertEqual(decoded.vectors, vector(1))
    }

    func testRejectsOutOfRangeTruncatedAndNonFiniteVectors() {
        XCTAssertNil(parse(row: 1, vectors: vector(1)))
        XCTAssertNil(parse(row: 0, vectors: Data()))
        XCTAssertNil(parse(row: 0, vectors: vector(.nan)))
    }

    private func parse(row: Int, vectors: Data) -> Data? {
        let metadata = Data("""
        {"version":1,"dimension":1,"modelRevision":1,"rowCount":1,"freeRows":[],"records":[{"fileId":{"namespace":5,"id":17},"captionPrimary":"Спящий кот","captionEnglish":"Sleeping cat","tags":["кот","сон","усталость"],"hasText":false,"revision":1,"timestamp":12,"primaryRow":\(row),"englishRow":-1}]}
        """.utf8)
        let input = DocumentStickerIndexWire.request(metadata: metadata, vectors: vectors)
        return input.flatMap { DocumentNativeParser.parse(data: $0, kind: DocumentNativeKind.stickerIndex.rawValue, surface: nil) }
    }

    private func vector(_ value: Float) -> Data {
        var bits = value.bitPattern.littleEndian
        return withUnsafeBytes(of: &bits) { Data($0) }
    }
}
