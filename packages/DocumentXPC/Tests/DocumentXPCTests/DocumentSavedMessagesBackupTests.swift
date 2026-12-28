@testable import DocumentServer
import DocumentXPC
import Foundation
import XCTest

final class DocumentSavedMessagesBackupTests: XCTestCase {
    private func parse(_ records: [[String: Any]]) throws -> DocumentSavedMessagesBackup? {
        let data = try JSONSerialization.data(withJSONObject: records)
        guard let output = DocumentNativeParser.parse(data: data, kind: DocumentNativeKind.savedMessagesBackup.rawValue, surface: nil) else { return nil }
        return try JSONDecoder().decode(DocumentSavedMessagesBackup.self, from: output)
    }

    private func record(_ id: String, account: Int64, kind: String) -> [String: Any] {
        ["id": id, "accountPeerId": account, "peerId": Int64(-123), "messageId": 42, "namespace": 0, "date": 1000, "authorName": "Маша", "text": "Текст", "kind": kind, "savedAt": 1100, "topicId": 0]
    }

    func testServiceReadsBackupBytesAndOwnedFileAfterCallerClosesIt() throws {
        let client = DocumentClient { [service = DocumentService.headless()] in service }
        let data = try JSONSerialization.data(withJSONObject: [record("a", account: 7, kind: "deleted")])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try FileHandle(forReadingFrom: url)
        let bytes = expectation(description: "bytes"), page = expectation(description: "page")
        client.parseSavedMessagesBackup(data) { backup in
            XCTAssertEqual(backup?.records.first?.id, "a")
            bytes.fulfill()
        }
        client.parseSavedMessagesFile(file: file, offset: 0, expected: nil) { value in
            XCTAssertEqual(value?.records.first?.id, "a")
            XCTAssertEqual(value?.complete, true)
            page.fulfill()
        }
        file.closeFile()
        wait(for: [bytes, page], timeout: 10)
    }

    func testPreservesAccountsVersionsAndAttachmentMetadata() throws {
        var deleted = record("a", account: 7, kind: "deleted")
        deleted["mediaPath"] = "/var/mobile/Containers/Data/Application/id/Saved Attachments/a.png"
        deleted["mediaKind"] = "photo"
        deleted["isSyntheticText"] = true
        deleted["mediaWidth"] = 1920
        deleted["mediaHeight"] = 1080
        deleted["mediaDuration"] = 2.5
        let edited = record("b", account: 9, kind: "edited")
        let result = try XCTUnwrap(parse([deleted, edited]))
        XCTAssertTrue(result.isValid)
        XCTAssertEqual(result.records.map(\.accountPeerId), [7, 9])
        XCTAssertEqual(result.records.map(\.kind), [.deleted, .edited])
        XCTAssertEqual(result.records[0].attachmentName, "a.png")
        XCTAssertEqual(result.records[0].sourceMediaPath, "/var/mobile/Containers/Data/Application/id/Saved Attachments/a.png")
        XCTAssertEqual(result.records[0].mediaKind, .photo)
        XCTAssertTrue(result.records[0].isSyntheticText)
        XCTAssertFalse(result.records[1].isSyntheticText)
        let roundTrip = try JSONDecoder().decode(DocumentSavedMessagesBackup.self, from: JSONEncoder().encode(result))
        XCTAssertTrue(roundTrip.records[0].isSyntheticText)
        var oldWire = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(result)) as? [String: Any])
        var oldRecords = try XCTUnwrap(oldWire["records"] as? [[String: Any]])
        oldRecords[0].removeValue(forKey: "isSyntheticText")
        oldWire["records"] = oldRecords
        let oldResult = try JSONDecoder().decode(DocumentSavedMessagesBackup.self, from: JSONSerialization.data(withJSONObject: oldWire))
        XCTAssertFalse(oldResult.records[0].isSyntheticText)
        XCTAssertEqual(result.records[0].mediaWidth, 1920)
        XCTAssertEqual(result.records[0].mediaDuration, 2.5)
        XCTAssertNil(result.records[1].attachmentName)
    }

    func testRejectsInvalidOrAmbiguousAttachmentPaths() throws {
        for path in ["..", "/folder/..", "/folder/", "x\\y", "/folder/hi\u{0}.png", "/folder/."] {
            var value = record("a", account: 7, kind: "deleted")
            value["mediaPath"] = path
            XCTAssertNil(try parse([value]), path)
        }
    }

    func testRejectsMalformedRecordWithoutDroppingIt() throws {
        var value = record("a", account: 7, kind: "deleted")
        value["kind"] = "unknown"
        XCTAssertNil(try parse([record("b", account: 7, kind: "edited"), value]))
        value["kind"] = "deleted"
        value["text"] = String(repeating: "x", count: DocumentSavedMessagesBackup.maximumTextBytes + 1)
        XCTAssertNil(try parse([value]))
    }

    func testRejectsInvalidReplyAndOversizedInput() throws {
        let data = Data(repeating: 32, count: DocumentSavedMessagesBackup.maximumInputBytes + 1)
        XCTAssertNil(DocumentNativeParser.parse(data: data, kind: DocumentNativeKind.savedMessagesBackup.rawValue, surface: nil))
        var value = record("a", account: 7, kind: "deleted")
        value["mediaPath"] = "/folder/safe.png"
        let backup = try XCTUnwrap(parse([value]))
        let encoded = try JSONEncoder().encode(backup)
        let forged = Data(String(decoding: encoded, as: UTF8.self).replacingOccurrences(of: "safe.png", with: "../unsafe").utf8)
        let decoded = try JSONDecoder().decode(DocumentSavedMessagesBackup.self, from: forged)
        XCTAssertFalse(decoded.isValid)
    }
    func testFilePagesPreserveEveryRecordAndRejectChanges() throws {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: nil))
        let file = try FileHandle(forUpdating: url)
        defer { try? file.close(); try? FileManager.default.removeItem(at: url) }
        var value = record("a", account: 7, kind: "deleted")
        value["text"] = String(repeating: "x", count: 24_000)
        let encoded = try JSONSerialization.data(withJSONObject: value)
        file.write(Data("[".utf8))
        for index in 0..<300 {
            if index > 0 { file.write(Data(",".utf8)) }
            file.write(encoded)
        }
        file.write(Data("]".utf8))
        let size = try file.seekToEnd()
        var offset: Int64 = 0
        var identity: DocumentStickerJSONLIdentity?
        var count = 0
        var continuation = DocumentSavedMessagesCursorState.start
        var first: DocumentSavedMessagesFilePage?
        repeat {
            let page = try DocumentSavedMessagesFileParser.parse(fd: file.fileDescriptor, offset: offset, expected: identity, continuation: continuation, cancelled: { false })
            if first == nil { first = page }
            XCTAssertTrue(page.isValid)
            XCTAssertGreaterThan(page.nextOffset, offset)
            identity = page.identity
            continuation = page.continuation
            count += page.records.count
            offset = page.nextOffset
            if page.complete { break }
        } while true
        XCTAssertEqual(count, 300)
        XCTAssertEqual(offset, Int64(size))
        let firstPage = try XCTUnwrap(first)
        XCTAssertFalse(firstPage.complete)
        file.write(Data("x".utf8))
        XCTAssertThrowsError(try DocumentSavedMessagesFileParser.parse(fd: file.fileDescriptor, offset: firstPage.nextOffset, expected: firstPage.identity, continuation: firstPage.continuation, cancelled: { false }))
    }

    func testFileRejectsTrailingCommaAndRequiresIdentityForContinuation() throws {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        let encoded = try JSONSerialization.data(withJSONObject: record("a", account: 7, kind: "edited"))
        var data = Data("[".utf8)
        data.append(encoded)
        data.append(Data(",]".utf8))
        try data.write(to: url)
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close(); try? FileManager.default.removeItem(at: url) }
        XCTAssertThrowsError(try DocumentSavedMessagesFileParser.parse(fd: file.fileDescriptor, offset: 0, expected: nil, cancelled: { false }))
        XCTAssertThrowsError(try DocumentSavedMessagesFileParser.parse(fd: file.fileDescriptor, offset: 1, expected: nil, cancelled: { false }))
    }

    func testStreamsWhitespaceAcrossPagesAndRejectsMalformedTail() throws {
        let value = try JSONSerialization.data(withJSONObject: record("a", account: 7, kind: "deleted"))
        let spaces = Data(repeating: 32, count: DocumentSavedMessagesFileLimits.maximumScanBytes + 30)
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        var input = Data("[".utf8)
        input.append(value)
        input.append(spaces)
        input.append(Data(",".utf8))
        input.append(value)
        input.append(Data("]".utf8))
        input.append(spaces)
        try input.write(to: url)
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close(); try? FileManager.default.removeItem(at: url) }
        var offset: Int64 = 0
        var expected: DocumentStickerJSONLIdentity?
        var continuation = DocumentSavedMessagesCursorState.start
        var count = 0
        repeat {
            let page = try DocumentSavedMessagesFileParser.parse(fd: file.fileDescriptor, offset: offset, expected: expected, continuation: continuation, cancelled: { false })
            XCTAssertGreaterThan(page.nextOffset, offset)
            XCTAssertLessThanOrEqual(page.nextOffset - offset, Int64(DocumentSavedMessagesFileLimits.maximumScanBytes))
            expected = page.identity
            offset = page.nextOffset
            continuation = page.continuation
            count += page.records.count
            if page.complete { break }
        } while true
        XCTAssertEqual(count, 2)
        XCTAssertEqual(offset, Int64(input.count))
    }

    func testRejectsMalformedJSONAfterLongWhitespace() throws {
        let value = try JSONSerialization.data(withJSONObject: record("a", account: 7, kind: "deleted"))
        let spaces = Data(repeating: 32, count: DocumentSavedMessagesFileLimits.maximumScanBytes + 30)
        for separator in [",", "]"] {
            let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
            var input = Data("[".utf8)
            input.append(value)
            input.append(Data(separator.utf8))
            input.append(spaces)
            input.append(Data((separator == "," ? "]" : "x").utf8))
            try input.write(to: url)
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close(); try? FileManager.default.removeItem(at: url) }
            var offset: Int64 = 0
            var expected: DocumentStickerJSONLIdentity?
            var continuation = DocumentSavedMessagesCursorState.start
            var rejected = false
            while offset < Int64(input.count) {
                do {
                    let page = try DocumentSavedMessagesFileParser.parse(fd: file.fileDescriptor, offset: offset, expected: expected, continuation: continuation, cancelled: { false })
                    XCTAssertGreaterThan(page.nextOffset, offset)
                    expected = page.identity
                    offset = page.nextOffset
                    continuation = page.continuation
                } catch {
                    rejected = true
                    break
                }
            }
            XCTAssertTrue(rejected)
        }
    }

}
