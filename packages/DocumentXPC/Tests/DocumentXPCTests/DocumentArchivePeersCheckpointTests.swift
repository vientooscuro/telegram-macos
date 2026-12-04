import Foundation
import XCTest
@testable import DocumentXPC
@testable import DocumentServer

final class DocumentArchivePeersCheckpointTests: XCTestCase {
    func testValidatedCheckpointRoundTripAndCorruption() throws {
        let scope = DocumentArchivePeersScope(profile: "test", accountRecord: -3, user: 42, sourceIdentity: Data(repeating: 2, count: 32))
        let value = DocumentArchivePeersCheckpoint(scope: scope, cursor: "cursor", generation: 9, scanning: true,
                                                   pending: [String(repeating: "a", count: 34)], retained: [], confirmed: [-8, 12])
        let json = try JSONEncoder().encode(value)
        let wire = try XCTUnwrap(DocumentNativeParser.parse(data: json, kind: DocumentNativeKind.archivePeersCheckpoint.rawValue, surface: nil))
        XCTAssertEqual(DocumentArchivePeersCheckpointWire.decode(wire), value)
        XCTAssertNil(DocumentArchivePeersCheckpointWire.decode(wire.dropLast()))
        XCTAssertNil(DocumentArchivePeersCheckpointWire.decode(wire + Data([0])))
        XCTAssertNil(DocumentArchivePeersCheckpointParser.parse(Data("{partial".utf8)))
        XCTAssertNil(DocumentArchivePeersCheckpointParser.parse(Data(repeating: 0, count: DocumentArchivePeersCheckpointWire.maximumInputBytes + 1)))
        let invalid = DocumentArchivePeersCheckpoint(scope: scope, cursor: nil, generation: 0, scanning: false,
                                                     pending: ["bad"], retained: [], confirmed: [])
        XCTAssertNil(DocumentArchivePeersCheckpointParser.parse(try JSONEncoder().encode(invalid)))
    }
}
