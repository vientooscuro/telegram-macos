import Darwin
import Foundation


let receiptRoot = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString, isDirectory: true)
try FileManager.default.createDirectory(at: receiptRoot, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: receiptRoot) }
var lease: PanelStickerJSONLInbox.Lease? = try PanelStickerJSONLInbox(root: receiptRoot).acquire()
precondition(lease != nil && (try! PanelStickerJSONLInbox(root: receiptRoot).acquire()) == nil, "concurrent importer acquired the inbox lease")
lease = nil
precondition((try! PanelStickerJSONLInbox(root: receiptRoot).acquire()) != nil, "released inbox lease stayed locked")
let receiptIdentity = DocumentStickerJSONLIdentity(device: 1, inode: 2, size: 3, modifiedSeconds: 4, modifiedNanoseconds: 5, changedSeconds: 6, changedNanoseconds: 7)
let receipt = PanelStickerJSONLInbox(root: receiptRoot)
precondition((try! receipt.begin(receiptIdentity)) == .started)
precondition((try! receipt.begin(receiptIdentity)) == .interrupted)
let restartedReceipt = PanelStickerJSONLInbox(root: receiptRoot)
precondition((try! restartedReceipt.begin(receiptIdentity)) == .interrupted, "restart retried an interrupted import")
try receipt.finish(receiptIdentity, status: .completed, imported: 9, rejected: 3, unmatched: 7)
try receipt.interrupt(receiptIdentity)
precondition((try! restartedReceipt.begin(receiptIdentity)) == .interrupted, "manual retry crash left a completed receipt")
try receipt.finish(receiptIdentity, status: .completed, imported: 9, rejected: 3, unmatched: 7)
let recoveredCounts = try receipt.status(receiptIdentity)
precondition(recoveredCounts.imported == 9 && recoveredCounts.rejected == 3 && recoveredCounts.unmatched == 7, "receipt lost counts")
precondition((try! restartedReceipt.begin(receiptIdentity)) == .completed, "completed file was retried")
let changedIdentity = DocumentStickerJSONLIdentity(device: 1, inode: 2, size: 4, modifiedSeconds: 4, modifiedNanoseconds: 5, changedSeconds: 6, changedNanoseconds: 8)
precondition(!PanelStickerJSONLInbox.matchesReceipt(source: receiptIdentity, current: changedIdentity), "manual retry matched a different source version")
precondition(PanelStickerJSONLInbox.matchesReceipt(source: receiptIdentity, current: receiptIdentity), "manual retry failed to match its source")
precondition((try! restartedReceipt.begin(changedIdentity)) == .started, "changed file was not detected")
try restartedReceipt.finish(changedIdentity, status: .failed)
try receipt.finish(receiptIdentity, status: .noMatches, imported: 0, rejected: 8, unmatched: 1)
precondition((try! receipt.status(receiptIdentity)).status == .noMatches && (try! receipt.status(changedIdentity)).status == .failed, "manual retry changed another receipt")
precondition((try! receipt.begin(changedIdentity)) == .failed, "failed file was retried")
let manualNewIdentity = DocumentStickerJSONLIdentity(device: 4, inode: 6, size: 7, modifiedSeconds: 8, modifiedNanoseconds: 9, changedSeconds: 10, changedNanoseconds: 11)
precondition((try! receipt.begin(manualNewIdentity)) == .started, "new manually selected inbox file could not create a receipt")
precondition((try! restartedReceipt.begin(manualNewIdentity)) == .interrupted, "automatic poll retried a new manual import after a crash")
let partialIdentity = DocumentStickerJSONLIdentity(device: 5, inode: 6, size: 7, modifiedSeconds: 8, modifiedNanoseconds: 9, changedSeconds: 10, changedNanoseconds: 11)
precondition((try! receipt.begin(partialIdentity)) == .started)
let partialPath = receiptRoot.appendingPathComponent("5-6-7-8-9-a-b").path
let partialFD = open(partialPath, O_WRONLY)
precondition(partialFD >= 0)
var partialByte: UInt8 = 42
precondition(pwrite(partialFD, &partialByte, 1, 1) == 1 && fsync(partialFD) == 0)
close(partialFD)
precondition((try! restartedReceipt.begin(partialIdentity)) == .interrupted, "crash during receipt counts hid interruption")
let modelIdentity = DocumentStickerJSONLIdentity(device: 2, inode: 2, size: 5, modifiedSeconds: 4, modifiedNanoseconds: 5, changedSeconds: 6, changedNanoseconds: 9)
precondition((try! receipt.begin(modelIdentity)) == .started)
try receipt.finish(modelIdentity, status: .modelUnavailable, imported: 4, rejected: 2, unmatched: 1)
let modelReceipt = try restartedReceipt.status(modelIdentity)
precondition(modelReceipt.status == .modelUnavailable && modelReceipt.imported == 4 && modelReceipt.rejected == 2 && modelReceipt.unmatched == 1, "model status or confirmed counts did not survive restart")
precondition((try! restartedReceipt.begin(modelIdentity)) == .modelUnavailable, "model failure was retried automatically")
let uncertainIdentity = DocumentStickerJSONLIdentity(device: 1, inode: 2, size: 5, modifiedSeconds: 4, modifiedNanoseconds: 5, changedSeconds: 6, changedNanoseconds: 9)
precondition((try! receipt.begin(uncertainIdentity)) == .started)
try receipt.finish(uncertainIdentity, status: .uncertain)
precondition((try! restartedReceipt.begin(uncertainIdentity)) == .uncertain, "uncertain file was retried")

precondition(PanelStickerJSONLInbox.terminalStatus(imported: 0, completed: true, uncertain: false, cancelled: false) == .noMatches, "empty import reported successful")
precondition(PanelStickerJSONLInbox.terminalStatus(imported: 2, completed: true, uncertain: false, cancelled: false) == .completed)
precondition(PanelStickerJSONLInbox.terminalStatus(imported: 2, completed: false, uncertain: false, cancelled: true) == .interrupted)
precondition(PanelStickerJSONLInbox.terminalStatus(imported: 2, completed: false, uncertain: true, cancelled: true) == .uncertain)
let writePermit = PanelStickerWorkerWritePermit()
writePermit.cancel()
var publishedAfterCancellation = false
do {
    try writePermit.commit { publishedAfterCancellation = true }
    fatalError("cancelled permit allowed a publication")
} catch PanelStickerWorkerWriteError.cancelled {}
precondition(!publishedAfterCancellation && !writePermit.isActive)

let inFlightPermit = PanelStickerWorkerWritePermit()
let enteredCommit = DispatchSemaphore(value: 0)
let releaseCommit = DispatchSemaphore(value: 0)
let finishedCommit = DispatchSemaphore(value: 0)
let finishedCancel = DispatchSemaphore(value: 0)
DispatchQueue.global().async {
    try! inFlightPermit.commit {
        enteredCommit.signal()
        releaseCommit.wait()
    }
    finishedCommit.signal()
}
precondition(enteredCommit.wait(timeout: .now() + 3) == .success)
DispatchQueue.global().async { inFlightPermit.cancel(); finishedCancel.signal() }
let cancelWasPrompt = finishedCancel.wait(timeout: .now() + 3) == .success
releaseCommit.signal()
precondition(cancelWasPrompt, "cancellation waited for in-flight I/O")
precondition(finishedCommit.wait(timeout: .now() + 3) == .success)
do {
    try inFlightPermit.commit { fatalError("later publication passed cancelled permit") }
    fatalError("cancelled permit allowed another publication")
} catch PanelStickerWorkerWriteError.cancelled {}

let missingPrimaryModel = PanelStickerJSONLEmbeddings.make(primary: "Привет", english: "hello", tags: ["cat"], embed: { _, script in script == .latin ? [1.0] : nil })
precondition(missingPrimaryModel == nil, "missing Cyrillic model produced a completed import")
let readyModels = PanelStickerJSONLEmbeddings.make(primary: "Привет", english: "hello", tags: ["cat"], embed: { _, _ in [1.0] })
precondition(readyModels?.primary != nil && readyModels?.english == [1.0])
let noPrimaryScript = PanelStickerJSONLEmbeddings.make(primary: "😀", english: "hello", tags: ["cat"], embed: { _, _ in [1.0] })
precondition(noPrimaryScript != nil && noPrimaryScript?.primary == nil, "scriptless caption should remain valid")
precondition(PanelStickerJSONLInbox.terminalStatus(imported: 2, completed: false, uncertain: false, cancelled: false, modelUnavailable: true) == .modelUnavailable, "missing model lost retry status")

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
