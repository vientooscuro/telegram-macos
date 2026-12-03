import Darwin
import Foundation

var firstFailure = PanelStickerJSONLProgress()
precondition(!firstFailure.record(.failure(PanelStickerIndexBuilderError.publicationUncertain), count: 10) && firstFailure.publicationUncertain && firstFailure.imported == 0, "first uncertain batch was reported as a normal failure")
var laterFailure = PanelStickerJSONLProgress()
precondition(laterFailure.record(.success(()), count: 10))
precondition(!laterFailure.record(.failure(PanelStickerIndexBuilderError.publicationUncertain), count: 7) && laterFailure.publicationUncertain && laterFailure.imported == 10, "later uncertain batch lost confirmed progress")
var ordinaryFailure = PanelStickerJSONLProgress()
precondition(!ordinaryFailure.record(.failure(PanelStickerIndexBuilderError.persistenceFailed), count: 10) && !ordinaryFailure.publicationUncertain, "ordinary failure was reported as uncertain publication")

@objc protocol TestStickerJSONLXPC {
    func parse(_ file: FileHandle, offset: Int64, reply: @escaping (Data?) -> Void)
}

final class TestStickerJSONLService: NSObject, TestStickerJSONLXPC, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: TestStickerJSONLXPC.self)
        connection.exportedObject = self
        connection.resume()
        return true
    }

    func parse(_ file: FileHandle, offset: Int64, reply: @escaping (Data?) -> Void) {
        let batch = try? DocumentStickerJSONLParser.parse(fd: file.fileDescriptor, offset: offset, expected: nil, cancelled: { false })
        reply(batch.flatMap { try? JSONEncoder().encode($0) })
    }
}

func record(_ id: Int, caption: String = "cat") -> String {
    "{\"id\":\"1_\(id)\",\"captionPrimary\":\"кот\",\"captionEnglish\":\"\(caption)\",\"tags\":[\"cat\",\"kitten\",\"pet\"],\"hasText\":false}"
}

var path = Array((NSTemporaryDirectory() + "sticker-jsonl-test-XXXXXX").utf8CString)
let fd = mkstemp(&path)
precondition(fd >= 0 && unlink(&path) == 0)
defer { close(fd) }
let lines = (0..<12).map { record($0) } + ["bad json", record(0, caption: "updated"), "", "{\"id\":\"not-an-id\"}"]
let input = Data((lines.joined(separator: "\n") + "\n").utf8)
precondition(input.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) } == input.count)
let first = try DocumentStickerJSONLParser.parse(fd: fd, offset: 0, expected: nil, cancelled: { false })
precondition(first.records.count == 10 && first.nextOffset > 0 && !first.complete)
let second = try DocumentStickerJSONLParser.parse(fd: fd, offset: first.nextOffset, expected: first.identity, cancelled: { false })
precondition(second.complete && second.records.count == 3 && second.rejected == 2)
precondition(second.records.last?.id == 0 && second.records.last?.captionEnglish == "updated")
let owned = PanelStickerJSONLSelection.select([first.records[0], first.records[1], second.records.last!]) { $0.namespace == 1 && $0.id == 0 }
precondition(owned.records.count == 1 && owned.unmatched == 1 && owned.records.values.first?.captionEnglish == "updated", "account filtering or last duplicate failed")
let beyond = try DocumentStickerJSONLParser.parse(fd: fd, offset: Int64(input.count), expected: first.identity, cancelled: { false })
precondition(beyond.complete && beyond.records.isEmpty)
let listener = NSXPCListener.anonymous()
let service = TestStickerJSONLService()
listener.delegate = service
listener.resume()
let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
connection.remoteObjectInterface = NSXPCInterface(with: TestStickerJSONLXPC.self)
connection.resume()
let done = DispatchSemaphore(value: 0)
var result: DocumentStickerJSONLBatch?
let proxy = connection.remoteObjectProxyWithErrorHandler { _ in done.signal() } as! TestStickerJSONLXPC
let shared = FileHandle(fileDescriptor: dup(fd), closeOnDealloc: true)
proxy.parse(shared, offset: 0) { data in
    result = data.flatMap { try? JSONDecoder().decode(DocumentStickerJSONLBatch.self, from: $0) }
    done.signal()
}
precondition(done.wait(timeout: .now() + 5) == .success && result?.isValid == true && result?.records.count == 10, "JSONL XPC transport failed")
connection.invalidate()
listener.invalidate()
let extra = Data("x".utf8)
precondition(extra.withUnsafeBytes { pwrite(fd, $0.baseAddress, $0.count, off_t(input.count)) } == 1)
do {
    _ = try DocumentStickerJSONLParser.parse(fd: fd, offset: 0, expected: first.identity, cancelled: { false })
    fatalError("changed input accepted")
} catch DocumentStickerJSONLError.changed {}
do {
    _ = try DocumentStickerJSONLParser.parse(fd: fd, offset: 0, expected: nil, cancelled: { true })
    fatalError("cancelled import continued")
} catch DocumentStickerJSONLError.cancelled {}
precondition(ftruncate(fd, 0) == 0)
let oversized = Data(repeating: 120, count: DocumentStickerJSONLLimits.maximumLineBytes + 1) + Data([10])
precondition(oversized.withUnsafeBytes { pwrite(fd, $0.baseAddress, $0.count, 0) } == oversized.count)
do {
    _ = try DocumentStickerJSONLParser.parse(fd: fd, offset: 0, expected: nil, cancelled: { false })
    fatalError("oversized line accepted")
} catch DocumentStickerJSONLError.invalid {}
precondition(ftruncate(fd, off_t(DocumentStickerJSONLLimits.maximumFileBytes + 1)) == 0)
do {
    _ = try DocumentStickerJSONLParser.parse(fd: fd, offset: 0, expected: nil, cancelled: { false })
    fatalError("oversized file accepted")
} catch DocumentStickerJSONLError.invalid {}
print("sticker JSONL parser checks passed")
