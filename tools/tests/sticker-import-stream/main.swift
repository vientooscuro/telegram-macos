import Darwin
import Foundation

@objc protocol TestStickerImportXPC {
    func parseStickerImport(_ metadata: FileHandle, vectors: FileHandle, output: FileHandle, monolithic: Bool, request: Int64, reply: @escaping (Data?) -> Void)
}

final class TestStickerImportService: NSObject, TestStickerImportXPC, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: TestStickerImportXPC.self)
        connection.exportedObject = self
        connection.resume()
        return true
    }
    func parseStickerImport(_ metadata: FileHandle, vectors: FileHandle, output: FileHandle, monolithic: Bool, request: Int64, reply: @escaping (Data?) -> Void) {
        reply(DocumentStickerImportFileParser.parse(metadata: metadata.fileDescriptor, vectors: vectors.fileDescriptor, output: output.fileDescriptor, monolithic: monolithic, cancelled: { false }))
    }
}

func check(_ value: @autoclosure () -> Bool, _ message: String) {
    guard value() else { fatalError(message) }
}

let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
if CommandLine.arguments.count > 2 && CommandLine.arguments[2] == "capacity-memory" {
    let metadataURL = directory.appendingPathComponent("capacity-records")
    let vectorsURL = directory.appendingPathComponent("capacity-vectors")
    _ = FileManager.default.createFile(atPath: metadataURL.path, contents: nil)
    _ = FileManager.default.createFile(atPath: vectorsURL.path, contents: Data())
    let writer = try FileHandle(forWritingTo: metadataURL)
    writer.write(Data("{\"version\":1,\"dimension\":0,\"modelRevision\":0,\"rowCount\":0,\"records\":[".utf8))
    var chunk = Data()
    for value in 0..<DocumentStickerPageLimits.maximumRecords {
        if value > 0 { chunk.append(44) }
        chunk.append(Data("{\"fileId\":{\"namespace\":1,\"id\":\(value)},\"captionPrimary\":\"\",\"captionEnglish\":\"\",\"tags\":[],\"revision\":1,\"primaryRow\":-1,\"englishRow\":-1}".utf8))
        if value % 1000 == 999 { writer.write(chunk); chunk.removeAll(keepingCapacity: true) }
    }
    writer.write(chunk)
    writer.write(Data("]}".utf8))
    writer.closeFile()
    let metadata = try FileHandle(forReadingFrom: metadataURL)
    let vectors = try FileHandle(forReadingFrom: vectorsURL)
    var count = 0
    try DocumentStickerImportStream.parse(metadata: metadata.fileDescriptor, vectors: vectors.fileDescriptor, cancelled: { false }) { page in
        guard let parsed = DocumentStickerIndexParser.parse(page), let index = DocumentWire.decode(DocumentStickerIndex.self, data: parsed) else { fatalError("capacity page was invalid") }
        count += index.records.count
    }
    check(count == DocumentStickerPageLimits.maximumRecords, "maximum index lost records")
    metadata.closeFile()
    vectors.closeFile()
    var usage = rusage()
    precondition(getrusage(RUSAGE_SELF, &usage) == 0)
    check(usage.ru_maxrss < 100 * 1024 * 1024, "maximum index import exceeded 100 MiB")
    print("maximum index import peak RSS: \(usage.ru_maxrss) bytes")
    exit(0)
}
if CommandLine.arguments.count > 2 && CommandLine.arguments[2] == "max-memory" {
    let metadataURL = directory.appendingPathComponent("maximum-record")
    let vectorsURL = directory.appendingPathComponent("maximum-vectors")
    _ = FileManager.default.createFile(atPath: metadataURL.path, contents: nil)
    _ = FileManager.default.createFile(atPath: vectorsURL.path, contents: Data(count: 2048 * 2 * 4))
    let writer = try FileHandle(forWritingTo: metadataURL)
    writer.write(Data("{\"version\":1,\"dimension\":2048,\"modelRevision\":1,\"rowCount\":2,\"records\":[{\"fileId\":{\"namespace\":1,\"id\":1},\"captionPrimary\":\"".utf8))
    let caption = Data(String(repeating: "\\u0000", count: 4096).utf8)
    writer.write(caption)
    writer.write(Data("\",\"captionEnglish\":\"".utf8))
    writer.write(caption)
    writer.write(Data("\",\"tags\":[".utf8))
    let tag = Data(String(repeating: "\\u0000", count: 8192).utf8)
    for position in 0..<192 {
        if position > 0 { writer.write(Data([44])) }
        writer.write(Data([34]))
        writer.write(tag)
        writer.write(Data([34]))
    }
    writer.write(Data("],\"revision\":1,\"primaryRow\":0,\"englishRow\":1}]}".utf8))
    writer.closeFile()
    let metadata = try FileHandle(forReadingFrom: metadataURL)
    let vectors = try FileHandle(forReadingFrom: vectorsURL)
    var template = Array(directory.appendingPathComponent("max-output-XXXXXX").path.utf8CString)
    let output = mkstemp(&template)
    precondition(output >= 0 && unlink(&template) == 0)
    let reply = DocumentStickerImportFileParser.parse(metadata: metadata.fileDescriptor, vectors: vectors.fileDescriptor, output: output, monolithic: false, cancelled: { false })
    check(reply != nil, "maximum valid record was rejected")
    close(output)
    metadata.closeFile()
    vectors.closeFile()
    var usage = rusage()
    precondition(getrusage(RUSAGE_SELF, &usage) == 0)
    check(usage.ru_maxrss < 100 * 1024 * 1024, "maximum valid record exceeded 100 MiB")
    print("maximum record peak RSS: \(usage.ru_maxrss) bytes")
    exit(0)
}
if CommandLine.arguments.count > 2 && CommandLine.arguments[2] == "memory" {
    let metadataURL = directory.appendingPathComponent("adversarial-metadata")
    let vectorsURL = directory.appendingPathComponent("adversarial-vectors")
    _ = FileManager.default.createFile(atPath: metadataURL.path, contents: nil)
    _ = FileManager.default.createFile(atPath: vectorsURL.path, contents: Data())
    let writer = try FileHandle(forWritingTo: metadataURL)
    writer.write(Data("{\"version\":1,\"dimension\":0,\"modelRevision\":0,\"rowCount\":0,\"records\":[{\"fileId\":{\"namespace\":1,\"id\":1},\"captionPrimary\":\"cat\",\"captionEnglish\":\"cat\",\"tags\":[],\"revision\":1,\"primaryRow\":-1,\"englishRow\":-1,\"unknown\":\"".utf8))
    let chunk = Data(repeating: 97, count: 64 * 1024)
    for _ in 0..<320 { writer.write(chunk) }
    writer.write(Data("\"}]}".utf8))
    writer.closeFile()
    let metadata = try FileHandle(forReadingFrom: metadataURL)
    let vectors = try FileHandle(forReadingFrom: vectorsURL)
    var count = 0
    try DocumentStickerImportStream.parse(metadata: metadata.fileDescriptor, vectors: vectors.fileDescriptor, cancelled: { false }) { _ in count += 1 }
    check(count == 1, "large unknown field did not stream")
    metadata.closeFile()
    let tagWriter = try FileHandle(forWritingTo: metadataURL)
    tagWriter.truncateFile(atOffset: 0)
    tagWriter.write(Data("{\"version\":1,\"dimension\":0,\"modelRevision\":0,\"rowCount\":0,\"records\":[{\"fileId\":{\"namespace\":1,\"id\":1},\"captionPrimary\":\"cat\",\"captionEnglish\":\"cat\",\"tags\":[".utf8))
    let tags = Data(String(repeating: "\"\",", count: 10000).utf8)
    for _ in 0..<100 { tagWriter.write(tags) }
    tagWriter.write(Data("\"\"],\"revision\":1,\"primaryRow\":-1,\"englishRow\":-1}]}".utf8))
    tagWriter.closeFile()
    let malicious = try FileHandle(forReadingFrom: metadataURL)
    do {
        try DocumentStickerImportStream.parse(metadata: malicious.fileDescriptor, vectors: vectors.fileDescriptor, cancelled: { false }) { _ in fatalError("malicious tags emitted a page") }
        fatalError("million tags were accepted")
    } catch {}
    malicious.closeFile()
    let optionalWriter = try FileHandle(forWritingTo: metadataURL)
    optionalWriter.truncateFile(atOffset: 0)
    optionalWriter.write(Data("{\"version\":1,\"dimension\":0,\"modelRevision\":0,\"rowCount\":0,\"records\":[{\"fileId\":{\"namespace\":1,\"id\":1},\"captionPrimary\":\"cat\",\"captionEnglish\":\"cat\",\"tags\":[],\"hasText\":[".utf8))
    for _ in 0..<100 { optionalWriter.write(tags) }
    optionalWriter.write(Data("\"\"],\"revision\":1,\"primaryRow\":-1,\"englishRow\":-1}]}".utf8))
    optionalWriter.closeFile()
    let optional = try FileHandle(forReadingFrom: metadataURL)
    var optionalPages = 0
    try DocumentStickerImportStream.parse(metadata: optional.fileDescriptor, vectors: vectors.fileDescriptor, cancelled: { false }) { _ in optionalPages += 1 }
    check(optionalPages == 1, "malformed optional field was not safely ignored")
    optional.closeFile()
    vectors.closeFile()
    var usage = rusage()
    precondition(getrusage(RUSAGE_SELF, &usage) == 0)
    check(usage.ru_maxrss < 100 * 1024 * 1024, "adversarial import exceeded 100 MiB")
    print("adversarial import peak RSS: \(usage.ru_maxrss) bytes")
    exit(0)
}
func run(_ metadata: Data, _ vectors: Data, cancelled: @escaping () -> Bool = { false }) throws -> [DocumentStickerIndex] {
    let metadataURL = directory.appendingPathComponent(UUID().uuidString)
    let vectorURL = directory.appendingPathComponent(UUID().uuidString)
    try metadata.write(to: metadataURL)
    try vectors.write(to: vectorURL)
    defer { try? FileManager.default.removeItem(at: metadataURL); try? FileManager.default.removeItem(at: vectorURL) }
    let metadataFile = try FileHandle(forReadingFrom: metadataURL)
    let vectorFile = try FileHandle(forReadingFrom: vectorURL)
    defer { metadataFile.closeFile(); vectorFile.closeFile() }
    var pages: [DocumentStickerIndex] = []
    try DocumentStickerImportStream.parse(metadata: metadataFile.fileDescriptor, vectors: vectorFile.fileDescriptor, cancelled: cancelled) { data in
        guard let parsed = DocumentStickerIndexParser.parse(data), let index = DocumentWire.decode(DocumentStickerIndex.self, data: parsed) else { fatalError("stream emitted invalid page") }
        pages.append(index)
    }
    return pages
}

let desc = StickerDescription(captionPrimary: "кот", captionEnglish: "cat", tags: ["cat"], hasText: false)
let emptyBuilder = try PanelStickerIndexBuilder(dimension: 2, modelRevision: 1, existing: nil)
let empty = try emptyBuilder.snapshot()
let emptyPages = try run(empty.metadata, empty.vectors)
check(emptyPages.count == 1 && emptyPages[0].records.isEmpty && emptyPages[0].dimension == 2 && emptyPages[0].modelRevision == 1, "empty iOS index did not round trip")
var builder = try PanelStickerIndexBuilder(dimension: 2, modelRevision: 1, existing: nil)
for value in 0..<12000 {
    try builder.upsert(id: StickerRankFileId(namespace: 1, id: Int64(value)), description: desc, timestamp: Int32(value), primary: [1, 0], english: [0, 1], primaryLanguage: "ru")
}
let input = try builder.snapshot()
let pages = try run(input.metadata, input.vectors)
check(pages.reduce(0, { $0 + $1.records.count }) == 12000, "large valid index lost records")
check(pages.count > 1, "large index was not paginated")
var largeMetadata = try JSONSerialization.jsonObject(with: input.metadata) as! [String: Any]
var largeRecords = largeMetadata["records"] as! [[String: Any]]
var extraRecord = largeRecords[0]
extraRecord["fileId"] = ["namespace": 1, "id": 12000]
extraRecord["primaryRow"] = 24000
extraRecord["englishRow"] = 24001
largeRecords.append(extraRecord)
largeMetadata["records"] = largeRecords
largeMetadata["rowCount"] = 24002
let overLimit = try JSONSerialization.data(withJSONObject: largeMetadata)
var overLimitVectors = input.vectors
overLimitVectors.append(Data(count: 2 * 2 * MemoryLayout<Float>.size))
let overLimitPages = try run(overLimit, overLimitVectors)
check(overLimitPages.reduce(0, { $0 + $1.records.count }) == 12001, "import rejected or lost a record over 12000")
check(overLimitPages.flatMap(\.records).contains { $0.fileId.id == 12000 && $0.primaryRow >= 0 && $0.englishRow >= 0 }, "import lost rows over 24000")
var excessiveMetadata = Data("{\"version\":1,\"dimension\":0,\"modelRevision\":0,\"rowCount\":0,\"records\":[".utf8)
for value in 0...DocumentStickerPageLimits.maximumRecords {
    if value > 0 { excessiveMetadata.append(44) }
    excessiveMetadata.append(Data("{\"fileId\":{\"namespace\":1,\"id\":\(value)},\"captionPrimary\":\"\",\"captionEnglish\":\"\",\"tags\":[],\"revision\":1,\"primaryRow\":-1,\"englishRow\":-1}".utf8))
}
excessiveMetadata.append(Data("]}".utf8))
do {
    _ = try run(excessiveMetadata, Data())
    fatalError("import exceeded its bounded record limit")
} catch DocumentStickerImportStreamError.invalid {}
let inputFileURL = directory.appendingPathComponent("monolithic")
try DocumentStickerIndexWire.request(metadata: input.metadata, vectors: input.vectors)!.write(to: inputFileURL)
let inputFile = try FileHandle(forReadingFrom: inputFileURL)
defer { inputFile.closeFile() }
var outputTemplate = Array(directory.appendingPathComponent("output-XXXXXX").path.utf8CString)
let output = mkstemp(&outputTemplate)
precondition(output >= 0 && unlink(&outputTemplate) == 0)
defer { close(output) }
let outputReply = DocumentStickerImportFileParser.parse(metadata: inputFile.fileDescriptor, vectors: inputFile.fileDescriptor, output: output, monolithic: true, cancelled: { false })!
let outputManifest = DocumentWire.decode(DocumentStickerPageManifest.self, data: outputReply)!
check(outputManifest.isValid && outputManifest.pages.count > 1, "monolithic output manifest invalid")
let outputHandle = FileHandle(fileDescriptor: dup(output), closeOnDealloc: true)
let validatedOutput = DocumentStickerImportOutput(file: outputHandle, manifest: outputManifest)!
check(validatedOutput.page(0) != nil, "validated import output was unreadable")
var original: UInt8 = 0
precondition(pread(output, &original, 1, 10) == 1)
var changed = original ^ 1
precondition(pwrite(output, &changed, 1, 10) == 1)
check(validatedOutput.page(0) == nil, "same-size output corruption was accepted")
precondition(pwrite(output, &original, 1, 10) == 1)
var outputOffset = 0
var outputRecords = 0
for page in outputManifest.pages {
    var bytes = Data(count: page.length)
    let amount = bytes.withUnsafeMutableBytes { pread(output, $0.baseAddress, page.length, off_t(outputOffset)) }
    check(amount == page.length, "short import output")
    let index = DocumentWire.decode(DocumentStickerIndex.self, data: DocumentStickerIndexParser.parse(bytes)!)!
    outputRecords += index.records.count
    outputOffset += page.length
}
check(outputRecords == 12000, "monolithic output lost records")
precondition(ftruncate(output, 0) == 0)
let cancelledOutput = DocumentStickerImportFileParser.parse(metadata: inputFile.fileDescriptor, vectors: inputFile.fileDescriptor, output: output, monolithic: true, cancelled: { true })
var outputInfo = stat()
check(cancelledOutput == nil && fstat(output, &outputInfo) == 0 && outputInfo.st_size == 0, "cancelled import retained partial output")
let listener = NSXPCListener.anonymous()
let service = TestStickerImportService()
listener.delegate = service
listener.resume()
let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
connection.remoteObjectInterface = NSXPCInterface(with: TestStickerImportXPC.self)
connection.resume()
let returned = DispatchSemaphore(value: 0)
var xpcReply: Data?
let proxy = connection.remoteObjectProxyWithErrorHandler { _ in returned.signal() } as! TestStickerImportXPC
let xpcOutput = FileHandle(fileDescriptor: dup(output), closeOnDealloc: true)
proxy.parseStickerImport(inputFile, vectors: inputFile, output: xpcOutput, monolithic: true, request: 1) { reply in
    xpcReply = reply
    returned.signal()
}
check(returned.wait(timeout: .now() + 15) == .success, "streaming import XPC timed out")
let xpcManifest = DocumentWire.decode(DocumentStickerPageManifest.self, data: xpcReply ?? Data())!
let xpcValidated = DocumentStickerImportOutput(file: xpcOutput, manifest: xpcManifest)!
check(xpcValidated.page(0) != nil && xpcManifest.pages.count > 1, "streaming import XPC output invalid")
connection.invalidate()
listener.invalidate()
let emptyMetaURL = directory.appendingPathComponent("empty-meta")
let emptyVectorURL = directory.appendingPathComponent("empty-vectors")
try empty.metadata.write(to: emptyMetaURL)
try empty.vectors.write(to: emptyVectorURL)
let emptyMetaFile = try FileHandle(forReadingFrom: emptyMetaURL)
let emptyVectorFile = try FileHandle(forReadingFrom: emptyVectorURL)
precondition(ftruncate(output, 0) == 0)
let emptyReply = DocumentStickerImportFileParser.parse(metadata: emptyMetaFile.fileDescriptor, vectors: emptyVectorFile.fileDescriptor, output: output, monolithic: false, cancelled: { false })!
let emptyManifest = DocumentWire.decode(DocumentStickerPageManifest.self, data: emptyReply)!
let emptyOutput = DocumentStickerImportOutput(file: FileHandle(fileDescriptor: dup(output), closeOnDealloc: true), manifest: emptyManifest)!
let emptyIndex = DocumentWire.decode(DocumentStickerIndex.self, data: DocumentStickerIndexParser.parse(emptyOutput.page(0)!)!)!
check(emptyManifest.pages.count == 1 && emptyIndex.records.isEmpty && emptyIndex.dimension == 2, "empty import output did not preserve index shape")
var interruptedRead = false
var retriedPages = 0
try DocumentStickerImportStream.parse(metadata: emptyMetaFile.fileDescriptor, vectors: emptyVectorFile.fileDescriptor, cancelled: { false }, scannerRead: { fd, pointer, length, offset in
    if !interruptedRead { interruptedRead = true; errno = EINTR; return -1 }
    return pread(fd, pointer, length, offset)
}) { _ in retriedPages += 1 }
check(interruptedRead && retriedPages == 1, "scanner did not retry EINTR")
emptyMetaFile.closeFile()
emptyVectorFile.closeFile()
precondition(ftruncate(output, 0) == 0)
let cancelledDuringOutput = DocumentStickerImportFileParser.parse(metadata: inputFile.fileDescriptor, vectors: inputFile.fileDescriptor, output: output, monolithic: true, cancelled: {
    var value = stat()
    return fstat(output, &value) == 0 && value.st_size > 0
})
var afterCancellation = stat()
check(cancelledDuringOutput == nil && fstat(output, &afterCancellation) == 0 && afterCancellation.st_size == 0, "partial page survived import cancellation")
var largeBuilder = try PanelStickerIndexBuilder(dimension: 2, modelRevision: 1, existing: nil)
let wide = StickerDescription(captionPrimary: String(repeating: "\0", count: 4096), captionEnglish: "cat", tags: Array(repeating: String(repeating: "\0", count: 8192), count: 192), hasText: true)
try largeBuilder.upsert(id: StickerRankFileId(namespace: 2, id: 9), description: wide, timestamp: 42, primary: [1, 0], english: [0, 1], primaryLanguage: "ru")
let large = try largeBuilder.snapshot()
let wideResult = try run(large.metadata, large.vectors)
check(wideResult.count == 1 && wideResult[0].records[0].tags.count == 192 && wideResult[0].records[0].timestamp == 42, "large single record lost metadata")
var damaged = input.metadata
damaged[damaged.count / 2] = 0
do { _ = try run(damaged, input.vectors); fatalError("middle corruption accepted") } catch {}
do { _ = try run(input.metadata.dropLast(), input.vectors); fatalError("truncated metadata accepted") } catch {}
do { _ = try run(input.metadata, input.vectors.dropLast()); fatalError("truncated vectors accepted") } catch {}
var invalidFloat = input.vectors
invalidFloat.replaceSubrange(0..<4, with: [0, 0, 192, 127])
do { _ = try run(input.metadata, invalidFloat); fatalError("non-finite vector accepted") } catch {}
var badEnd = input.metadata
badEnd.append(0)
do { _ = try run(badEnd, input.vectors); fatalError("trailing data accepted") } catch {}
let unicode = Data("{\"version\":1,\"dimension\":0,\"modelRevision\":0,\"rowCount\":0,\"records\":[{\"fileId\":{\"namespace\":1,\"id\":2},\"captionPrimary\":\"\\ud83d\\ude00\",\"captionEnglish\":\"ok\",\"tags\":[],\"revision\":1,\"primaryRow\":-1,\"englishRow\":-1}]}".utf8)
let unicodePages = try run(unicode, Data())
check(unicodePages[0].records[0].captionPrimary == "😀", "valid surrogate pair was not preserved")
let invalidSurrogate = Data(String(decoding: unicode, as: UTF8.self).replacingOccurrences(of: "\\ude00", with: "\\u0000").utf8)
do { _ = try run(invalidSurrogate, Data()); fatalError("unpaired surrogate accepted") } catch {}
let escapedLanguage = String(repeating: "\\u0061", count: 64)
let languageMetadata = Data("{\"version\":1,\"dimension\":0,\"modelRevision\":0,\"rowCount\":0,\"records\":[{\"fileId\":{\"namespace\":1,\"id\":3},\"captionPrimary\":\"ok\",\"captionEnglish\":\"ok\",\"tags\":[],\"primaryLanguage\":\"\(escapedLanguage)\",\"revision\":1,\"primaryRow\":-1,\"englishRow\":-1}]}".utf8)
let languagePages = try run(languageMetadata, Data())
check(languagePages[0].records[0].primaryLanguage == String(repeating: "a", count: 64), "valid escaped language was lost")
let movingMetaURL = directory.appendingPathComponent("moving-meta")
let movingVectorURL = directory.appendingPathComponent("moving-vectors")
try input.metadata.write(to: movingMetaURL)
try input.vectors.write(to: movingVectorURL)
let movingMeta = open(movingMetaURL.path, O_RDWR)
let movingVectors = open(movingVectorURL.path, O_RDONLY)
precondition(movingMeta >= 0 && movingVectors >= 0)
var sourceChecks = 0
do {
    try DocumentStickerImportStream.parse(metadata: movingMeta, vectors: movingVectors, cancelled: {
        sourceChecks += 1
        if sourceChecks == 2 { var byte: UInt8 = 32; precondition(pwrite(movingMeta, &byte, 1, 0) == 1) }
        return false
    }) { _ in fatalError("changed source emitted a page") }
    fatalError("source mutation during snapshot was accepted")
} catch {}
close(movingMeta)
close(movingVectors)
let movingWireURL = directory.appendingPathComponent("moving-wire")
try DocumentStickerIndexWire.request(metadata: input.metadata, vectors: input.vectors)!.write(to: movingWireURL)
let movingWire = open(movingWireURL.path, O_RDWR)
precondition(movingWire >= 0)
var monolithicChecks = 0
do {
    try DocumentStickerImportStream.parse(metadata: movingWire, vectors: movingWire, monolithic: true, cancelled: {
        monolithicChecks += 1
        if monolithicChecks == 2 { var byte: UInt8 = 255; precondition(pwrite(movingWire, &byte, 1, 0) == 1) }
        return false
    }) { _ in fatalError("changed monolithic source emitted a page") }
    fatalError("monolithic header mutation was accepted")
} catch {}
close(movingWire)
var checks = 0
do {
    _ = try run(input.metadata, input.vectors, cancelled: { checks += 1; return checks > 2 })
    fatalError("cancelled import completed")
} catch {}
print("sticker import stream checks passed")
