import Darwin
import DocumentXPC
import Foundation

let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: root) }
let fileURL = root.appendingPathComponent("legacy.json")
func record(_ index: Int) -> [String: Any] {
    ["id": "\(index)", "accountPeerId": 1, "peerId": 2, "messageId": index, "namespace": 0, "date": 10, "authorName": "Author", "text": "Text", "kind": "edited", "savedAt": 11, "topicId": 0, "mediaPath": "/test/Saved Attachments/example.png", "mediaKind": "photo", "isSyntheticText": true]
}
let records = (0..<300).map(record)
try JSONSerialization.data(withJSONObject: records).write(to: fileURL)
let file = try FileHandle(forReadingFrom: fileURL)
var offset: Int64 = 0
var identity: DocumentStickerJSONLIdentity?
var continuation: DocumentSavedMessagesCursorState = .start
var count = 0
repeat {
    let page = try DocumentSavedMessagesFileParser.parse(fd: file.fileDescriptor, offset: offset, expected: identity, continuation: continuation, cancelled: { false })
    precondition(page.records.count <= 256)
    for value in page.records {
        precondition(value.sourceMediaPath == "/test/Saved Attachments/example.png" && value.attachmentName == "example.png")
        precondition(value.isSyntheticText && value.sourceMetadataVersion == 1)
    }
    count += page.records.count
    offset = page.nextOffset
    identity = page.identity
    continuation = page.continuation
    if page.complete { break }
} while true
precondition(count == 300)
let invalidURL = root.appendingPathComponent("invalid.json")
try Data("[{bad}]".utf8).write(to: invalidURL)
let invalidFile = try FileHandle(forReadingFrom: invalidURL)
do { _ = try DocumentSavedMessagesFileParser.parse(fd: invalidFile.fileDescriptor, offset: 0, expected: nil, cancelled: { false }); fatalError("malformed input accepted") } catch {}
let oversizedURL = root.appendingPathComponent("oversized.json")
FileManager.default.createFile(atPath: oversizedURL.path, contents: nil)
let oversized = open(oversizedURL.path, O_RDWR)
precondition(oversized >= 0 && ftruncate(oversized, off_t(8 * 1024 * 1024 * 1024 + 1)) == 0)
do { _ = try DocumentSavedMessagesFileParser.parse(fd: oversized, offset: 0, expected: nil, cancelled: { false }); fatalError("oversized file accepted") } catch {}
close(oversized)
let compatibilityURL = root.appendingPathComponent("compatibility.json")
var compatibilityRecord = record(1)
compatibilityRecord["text"] = String(repeating: "t", count: 128 * 1024 + 1)
compatibilityRecord["authorName"] = String(repeating: "a", count: 4097)
compatibilityRecord["mediaPath"] = "odd\\legacy-path"
try JSONSerialization.data(withJSONObject: [compatibilityRecord]).write(to: compatibilityURL)
let compatibilityFile = try FileHandle(forReadingFrom: compatibilityURL)
do { _ = try DocumentSavedMessagesFileParser.parse(fd: compatibilityFile.fileDescriptor, offset: 0, expected: nil, cancelled: { false }); fatalError("strict parser accepted legacy-only record") } catch {}
let legacyPage = try DocumentSavedMessagesFileParser.parse(fd: compatibilityFile.fileDescriptor, offset: 0, expected: nil, legacy: true, cancelled: { false })
precondition(legacyPage.records.count == 1 && legacyPage.records[0].text.utf8.count == 128 * 1024 + 1)
precondition(legacyPage.records[0].authorName.utf8.count == 4097 && legacyPage.records[0].sourceMediaPath == "odd\\legacy-path")
precondition(legacyPage.isValid(legacy: true) && !legacyPage.isValid)
print("legacy XPC parser tests passed")
