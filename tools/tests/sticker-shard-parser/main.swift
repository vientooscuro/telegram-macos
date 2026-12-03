import Foundation
import CommonCrypto
import Darwin

@objc protocol TestStickerPageXPC {
    func parseStickerPage(_ file: FileHandle, length: Int64, digest: Data, request: Int64, reply: @escaping (Data?) -> Void)
}

final class TestStickerPageService: NSObject, TestStickerPageXPC, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: TestStickerPageXPC.self)
        connection.exportedObject = self
        connection.resume()
        return true
    }

    func parseStickerPage(_ file: FileHandle, length: Int64, digest: Data, request: Int64, reply: @escaping (Data?) -> Void) {
        let result = DocumentStickerPageFileParser.parse(descriptor: file.fileDescriptor, length: Int(length), digest: digest, cancelled: { false })
        reply(result.flatMap(DocumentWire.encode))
    }
}

func readAll(_ snapshot: PanelStickerAtomicShards.Snapshot) -> [Data?] {
    (0..<PanelStickerAtomicShards.shardCount).map { try! snapshot.readShard($0) }
}

func check(_ value: @autoclosure () -> Bool, _ message: String) {
    guard value() else { fatalError(message) }
}

if CommandLine.arguments.contains("capacity-memory") {
    let decoder = JSONDecoder()
    var headers: [PanelStickerPageHeader] = []
    var records: [DocumentStickerIndex.Record] = []
    for value in 0..<DocumentStickerPageLimits.maximumRecords {
        let json = "{\"fileId\":{\"namespace\":9,\"id\":\(value)},\"captionPrimary\":\"\",\"captionEnglish\":\"\",\"tags\":[],\"revision\":1,\"primaryRow\":-1,\"englishRow\":-1}"
        records.append(try decoder.decode(DocumentStickerIndex.Record.self, from: Data(json.utf8)))
        if records.count == 10000 || value + 1 == DocumentStickerPageLimits.maximumRecords {
            let index = DocumentStickerIndex(dimension: 0, modelRevision: 0, rowCount: 0, records: records, vectors: Data())
            check(index.isValid, "capacity page is invalid")
            headers.append(PanelStickerPageHeader(index))
            records.removeAll(keepingCapacity: false)
        }
    }
    let catalog = try PanelStickerPageCatalog(pages: headers)
    let existingID = StickerRankFileId(namespace: 9, id: 0)
    let newID = StickerRankFileId(namespace: 9, id: Int64(DocumentStickerPageLimits.maximumRecords))
    let description = StickerDescription(captionPrimary: "cat", captionEnglish: "cat", tags: [], hasText: false)
    let existing = PanelStickerIndexUpdate(id: existingID, description: description, primaryLanguage: "en", timestamp: 1, primary: nil, english: nil)
    let added = PanelStickerIndexUpdate(id: newID, description: description, primaryLanguage: "en", timestamp: 1, primary: nil, english: nil)
    let existingPages = try catalog.pagesToUpdate([existing, existing], includeLast: false)
    check(existingPages == [0], "existing records were counted as new")
    do {
        _ = try catalog.pagesToUpdate([added], includeLast: false)
        fatalError("catalog exceeded its bounded record limit")
    } catch PanelStickerIndexBuilderError.indexTooLarge {}
    var usage = rusage()
    precondition(getrusage(RUSAGE_SELF, &usage) == 0)
    check(usage.ru_maxrss < 100 * 1024 * 1024, "maximum catalog exceeded 100 MiB")
    print("maximum catalog peak RSS: \(usage.ru_maxrss) bytes")
    exit(0)
}

let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
defer { try? FileManager.default.removeItem(at: directory) }
let id = StickerRankFileId(namespace: 5, id: 17)
let position = DocumentStickerShardWire.position(namespace: id.namespace, id: id.id)
var builder = try PanelStickerIndexBuilder(dimension: 2, modelRevision: 1, existing: nil)
try builder.upsert(id: id, description: StickerDescription(captionPrimary: "кот", captionEnglish: "cat", tags: ["cat"], hasText: true), timestamp: 12, primary: [0, 1], english: [1, 0], primaryLanguage: "ru")
let index = try builder.snapshot()
let shard = DocumentStickerIndexWire.request(metadata: index.metadata, vectors: index.vectors)!
let store = PanelStickerAtomicShards(root: directory)
let snapshot = try store.publish(changes: [position: shard], expected: nil)
let input = DocumentStickerShardWire.request(manifest: snapshot.manifest, shards: readAll(snapshot))!
let reply = DocumentStickerShardParser.parse(input)!
let decoded = DocumentWire.decode(DocumentStickerShardIndex.self, data: reply)!
check(decoded.isValid && decoded.shards[position]?.records.first?.fileId.id == id.id, "valid generation failed")
for slot in 0..<DocumentStickerShardWire.shardCount {
    let partInput = DocumentStickerShardWire.partRequest(manifest: snapshot.manifest, position: slot, shard: try snapshot.readShard(slot))!
    let partReply = DocumentStickerShardParser.parsePart(partInput)!
    let part = DocumentWire.decode(DocumentStickerShardPart.self, data: partReply)!
    check(part.isValid && part.position == slot, "valid shard part failed")
}
let partitioned = try PanelStickerShardBuilder.partition(decoded.shards[position]!)
check(partitioned.count == 1 && partitioned[position] != nil, "legacy partition failed")
let update = PanelStickerIndexUpdate(id: id, description: StickerDescription(captionPrimary: "кошка", captionEnglish: "cat", tags: ["cat"], hasText: true), primaryLanguage: "ru", timestamp: 13, primary: [1, 0], english: [0, 1])
let changes = try PanelStickerShardBuilder.update(shards: decoded.shards, updates: [update], dimension: 2, modelRevision: 1)
check(changes.count == 1 && changes[position] != nil, "batch rewrote an unrelated shard")
let updated = try store.publish(changes: changes, expected: snapshot)
let updatedInput = DocumentStickerShardWire.request(manifest: updated.manifest, shards: readAll(updated))!
let updatedReply = DocumentStickerShardParser.parse(updatedInput)!
let updatedIndex = DocumentWire.decode(DocumentStickerShardIndex.self, data: updatedReply)!
check(updatedIndex.shards[position]?.records.first?.timestamp == 13, "updated record was not preserved")

var modified = readAll(snapshot)
var corrupted = modified[position]!
corrupted[corrupted.count - 1] ^= 1
modified[position] = corrupted
check(DocumentStickerShardParser.parse(DocumentStickerShardWire.request(manifest: snapshot.manifest, shards: modified)!) == nil, "changed shard passed manifest verification")
check(DocumentStickerShardParser.parsePart(DocumentStickerShardWire.partRequest(manifest: snapshot.manifest, position: position, shard: corrupted)!) == nil, "changed shard part passed manifest verification")
var missing = readAll(snapshot)
missing[position] = nil
check(DocumentStickerShardParser.parse(DocumentStickerShardWire.request(manifest: snapshot.manifest, shards: missing)!) == nil, "missing shard passed manifest verification")

let wrongPosition = (position + 1) % DocumentStickerShardWire.shardCount
let wrong = try store.publish(changes: [position: Data(), wrongPosition: shard], expected: updated)
check(DocumentStickerShardParser.parse(DocumentStickerShardWire.request(manifest: wrong.manifest, shards: readAll(wrong))!) == nil, "record in wrong shard accepted")

var largeBuilder = try PanelStickerIndexBuilder(dimension: 2048, modelRevision: 1, existing: nil)
let largeTag = String(repeating: "\0", count: 8192)
let largeCaption = String(repeating: "\0", count: 4096)
let largeVector = Array(repeating: Float(0.5), count: 2048)
try largeBuilder.upsert(id: id, description: StickerDescription(captionPrimary: largeCaption, captionEnglish: largeCaption, tags: Array(repeating: largeTag, count: 192), hasText: false), timestamp: 0, primary: largeVector, english: largeVector)
let largeSnapshot = try largeBuilder.snapshot()
let largeWire = DocumentStickerIndexWire.request(metadata: largeSnapshot.metadata, vectors: largeSnapshot.vectors)!
check(largeWire.count > DocumentStickerShardWire.maximumShardBytes, "large fixture did not exceed the v1 shard limit")
check(DocumentStickerIndexParser.parse(largeWire) != nil, "large fixture is not a valid legacy index")
var largeDigestBytes = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
largeWire.withUnsafeBytes { _ = CC_SHA256($0.baseAddress, CC_LONG($0.count), &largeDigestBytes) }
let largeDigest = Data(largeDigestBytes)
let largeFile = directory.appendingPathComponent("large-page")
try largeWire.write(to: largeFile)
precondition(chmod(largeFile.path, 0o600) == 0)
let largeHandle = try FileHandle(forReadingFrom: largeFile)
defer { largeHandle.closeFile() }
let listener = NSXPCListener.anonymous()
let service = TestStickerPageService()
listener.delegate = service
listener.resume()
let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
connection.remoteObjectInterface = NSXPCInterface(with: TestStickerPageXPC.self)
connection.resume()
let returned = DispatchSemaphore(value: 0)
var xpcResult: Data?
let proxy = connection.remoteObjectProxyWithErrorHandler { _ in returned.signal() } as! TestStickerPageXPC
proxy.parseStickerPage(largeHandle, length: Int64(largeWire.count), digest: largeDigest, request: 1) { data in
    xpcResult = data
    returned.signal()
}
check(returned.wait(timeout: .now() + 10) == .success, "file descriptor XPC timed out")
check(DocumentWire.decode(DocumentStickerIndex.self, data: xpcResult ?? Data())?.records.first?.tags.count == 192, "file descriptor XPC parse failed")
connection.invalidate()
listener.invalidate()
check(DocumentStickerPageFileParser.parse(descriptor: largeHandle.fileDescriptor, length: largeWire.count, digest: largeDigest, cancelled: { false })?.records.first?.tags.count == 192, "streamed file parse failed")
var fileChecks = 0
check(DocumentStickerPageFileParser.parse(descriptor: largeHandle.fileDescriptor, length: largeWire.count, digest: largeDigest, cancelled: { fileChecks += 1; return fileChecks > 1 }) == nil, "file stream cancellation ignored")
check(DocumentStickerPageFileParser.parse(descriptor: largeHandle.fileDescriptor, length: largeWire.count - 1, digest: largeDigest, cancelled: { false }) == nil, "truncated page length accepted")
check(DocumentStickerPageFileParser.parse(descriptor: largeHandle.fileDescriptor, length: largeWire.count, digest: Data(repeating: 0, count: 32), cancelled: { false }) == nil, "file with incorrect digest accepted")
precondition(chmod(largeFile.path, 0o644) == 0)
check(DocumentStickerPageFileParser.parse(descriptor: largeHandle.fileDescriptor, length: largeWire.count, digest: largeDigest, cancelled: { false }) == nil, "publicly readable page accepted")
precondition(chmod(largeFile.path, 0o600) == 0)
let manifestV2 = DocumentStickerPageManifest(pages: [.init(length: largeWire.count, digest: largeDigest)])
let manifestV2Bytes = DocumentStickerPageManifestWire.encode(manifestV2)!
let manifestV2Reply = DocumentStickerPageManifestParser.parse(manifestV2Bytes)!
let verifiedManifestV2 = DocumentWire.decode(DocumentStickerPageManifest.self, data: manifestV2Reply)!
check(verifiedManifestV2.pages.count == 1 && verifiedManifestV2.pages[0].digest == largeDigest, "v2 manifest round trip failed")
check(DocumentStickerPageManifestParser.parse(manifestV2Bytes.dropLast()) == nil, "truncated v2 manifest accepted")
var wrongVersion = manifestV2Bytes
wrongVersion[6] = 49
check(DocumentStickerPageManifestParser.parse(wrongVersion) == nil, "v2 manifest accepted wrong version")
func streamLarge(_ mutate: (Int, Data) -> Data?, stopBefore: Int? = nil) -> DocumentStickerIndex? {
    let accumulator = DocumentStickerStreamAccumulator(length: largeWire.count, digest: largeDigest)!
    var offset = 0
    var part = 0
    while offset < largeWire.count {
        if stopBefore == part { accumulator.cancel(); return accumulator.finish() }
        let end = min(offset + DocumentStickerStreamAccumulator.maximumChunkBytes, largeWire.count)
        guard let chunk = mutate(part, largeWire.subdata(in: offset..<end)), accumulator.append(chunk) else { return nil }
        offset = end
        part += 1
    }
    return accumulator.finish()
}
let streamedLarge = streamLarge { _, part in part }!
check(streamedLarge.records.first?.tags.count == 192, "large streaming round trip failed")
var rebuiltPages = 0
try PanelStickerPagePartition.forEachPage(streamedLarge) { page in
    guard let reply = DocumentStickerIndexParser.parse(page),
          let index = DocumentWire.decode(DocumentStickerIndex.self, data: reply) else { fatalError("rebuilt page rejected") }
    check(index.records.first?.tags == streamedLarge.records.first?.tags, "large record changed during pagination")
    check(index.vectors == streamedLarge.vectors, "large record vectors changed during pagination")
    rebuiltPages += 1
}
check(rebuiltPages == 1, "large record was split across logical pages")
var unevenBuilder = try PanelStickerIndexBuilder(dimension: 0, modelRevision: 0, existing: nil)
var unevenIDs: [StickerRankFileId] = []
var candidate: Int64 = 0
while unevenIDs.count < 12 {
    let next = StickerRankFileId(namespace: 5, id: candidate)
    candidate += 1
    guard DocumentStickerShardWire.position(namespace: next.namespace, id: next.id) == position else { continue }
    unevenIDs.append(next)
    let description = StickerDescription(captionPrimary: "", captionEnglish: "", tags: Array(repeating: String(repeating: "中", count: 8192), count: 8), hasText: false)
    try unevenBuilder.upsert(id: next, description: description, timestamp: 0, primary: nil, english: nil)
}
let uneven = try unevenBuilder.snapshot()
let unevenWire = DocumentStickerIndexWire.request(metadata: uneven.metadata, vectors: uneven.vectors)!
let unevenIndex = DocumentWire.decode(DocumentStickerIndex.self, data: DocumentStickerIndexParser.parse(unevenWire)!)!
var pagedIDs = Set<Int64>()
var unevenPages = 0
var unevenIndexes: [DocumentStickerIndex] = []
try PanelStickerPagePartition.forEachPage(unevenIndex) { page in
    let parsed = DocumentWire.decode(DocumentStickerIndex.self, data: DocumentStickerIndexParser.parse(page)!)!
    unevenIndexes.append(parsed)
    unevenPages += 1
    for record in parsed.records { check(pagedIDs.insert(record.fileId.id).inserted, "duplicate record in pages") }
}
check(unevenPages > 1 && pagedIDs.count == unevenIDs.count, "uneven records were lost during pagination")
let replacementID = unevenIDs[0]
let addedID = StickerRankFileId(namespace: 7, id: 999999999)
let replacementDescription = StickerDescription(captionPrimary: "updated", captionEnglish: "updated", tags: ["updated"], hasText: false)
let updates = [replacementID, addedID].map { PanelStickerIndexUpdate(id: $0, description: replacementDescription, primaryLanguage: "en", timestamp: 1, primary: nil, english: nil) }
var updatedIDs = Set<Int64>()
var reusedPages = 0
try PanelStickerPageUpdates.forEachPage(indexes: unevenIndexes, updates: updates, dimension: 0, modelRevision: 0) { page in
    let index: DocumentStickerIndex
    switch page {
    case let .existing(position): reusedPages += 1; index = unevenIndexes[position]
    case let .data(bytes): index = DocumentWire.decode(DocumentStickerIndex.self, data: DocumentStickerIndexParser.parse(bytes)!)!
    }
    for record in index.records { check(updatedIDs.insert(record.fileId.id).inserted, "updated page duplicated record") }
}
check(reusedPages > 0 && updatedIDs == Set(unevenIDs.map(\.id) + [addedID.id]), "incremental pages lost or rewrote unrelated records")
var fullBuilder = try PanelStickerIndexBuilder(dimension: 0, modelRevision: 0, existing: nil)
for value in 0..<11990 {
    try fullBuilder.upsert(id: StickerRankFileId(namespace: 9, id: Int64(value)), description: replacementDescription, timestamp: 1, primary: nil, english: nil)
}
let fullSnapshot = try fullBuilder.snapshot()
let fullWire = DocumentStickerIndexWire.request(metadata: fullSnapshot.metadata, vectors: fullSnapshot.vectors)!
let fullIndex = DocumentWire.decode(DocumentStickerIndex.self, data: DocumentStickerIndexParser.parse(fullWire)!)!
var fullPages: [DocumentStickerIndex] = []
try PanelStickerPagePartition.forEachPage(fullIndex) { bytes in
    fullPages.append(DocumentWire.decode(DocumentStickerIndex.self, data: DocumentStickerIndexParser.parse(bytes)!)!)
}
let fullUpdates = (11990..<12000).map { PanelStickerIndexUpdate(id: StickerRankFileId(namespace: 9, id: Int64($0)), description: replacementDescription, primaryLanguage: "en", timestamp: 1, primary: nil, english: nil) }
var outputPageCount = 0
var outputRecordCount = 0
var committedPages: [DocumentStickerIndex] = []
try PanelStickerPageUpdates.forEachPage(indexes: fullPages, updates: fullUpdates, dimension: 0, modelRevision: 0) { page in
    outputPageCount += 1
    let committed: DocumentStickerIndex
    switch page {
    case let .existing(position): committed = fullPages[position]
    case let .data(bytes): committed = DocumentWire.decode(DocumentStickerIndex.self, data: DocumentStickerIndexParser.parse(bytes)!)!
    }
    committedPages.append(committed)
    outputRecordCount += committed.records.count
}
check(outputRecordCount == 12000 && outputPageCount <= fullPages.count + 1, "full collection did not pack new records")
let beyondUpdate = PanelStickerIndexUpdate(id: StickerRankFileId(namespace: 9, id: 12000), description: replacementDescription, primaryLanguage: nil, timestamp: 1, primary: nil, english: nil)
var beyondPages: [DocumentStickerIndex] = []
try PanelStickerPageUpdates.forEachPage(indexes: committedPages, updates: [beyondUpdate], dimension: 0, modelRevision: 0) { page in
    switch page {
    case let .existing(position): beyondPages.append(committedPages[position])
    case let .data(bytes): beyondPages.append(DocumentWire.decode(DocumentStickerIndex.self, data: DocumentStickerIndexParser.parse(bytes)!)!)
    }
}
let beyondCatalog = try PanelStickerPageCatalog(pages: beyondPages.map(PanelStickerPageHeader.init))
check(beyondPages.reduce(0, { $0 + $1.records.count }) == 12001, "paged update rejected or lost a record over 12000")
check(beyondCatalog.page(for: beyondUpdate.id) != nil, "catalog lost a record over 12000")
check(beyondPages.flatMap(\.records).first { $0.fileId.id == 12000 }?.primaryLanguage == nil, "JSONL import invented a language")
let rankCandidates = (0..<240).map { value in
    StickerRankCandidate(fileId: StickerRankFileId(namespace: 1, id: Int64(value)), vector: [Float(value % 100) / 100, 0], tags: value % 7 == 0 ? ["cat"] : ["dog"])
}
check(PanelStickerRankSafety.vector([3e38, 3e38]) == nil, "overflowing vector was accepted for scoring")
check(PanelStickerRankSafety.vector([Float.nan, 1]) == nil, "non-finite vector was accepted for scoring")
check(PanelStickerRankSafety.vector([1, 0]) == [1, 0], "normal vector was rejected")
let badVectorCandidate = StickerRankCandidate(fileId: StickerRankFileId(namespace: 1, id: 999), vector: PanelStickerRankSafety.vector([3e38, 3e38]), tags: ["cat"])
let lexicalFallback = StickerRanker.rank(queryVector: [1, 0], queryTokens: ["cat"], candidates: [badVectorCandidate], threshold: 0.35, limit: 60)
check(lexicalFallback.count == 1 && lexicalFallback[0].score.isFinite, "invalid vector broke lexical fallback")
let fullRanking = StickerRanker.rank(queryVector: [1, 0], queryTokens: ["cat"], candidates: rankCandidates, threshold: 0.35, limit: 60)
var pagedRanking: [StickerRankResult] = []
for start in stride(from: 0, to: rankCandidates.count, by: 40) {
    let page = Array(rankCandidates[start..<min(start + 40, rankCandidates.count)])
    let ranked = StickerRanker.rank(queryVector: [1, 0], queryTokens: ["cat"], candidates: page, threshold: 0.35, limit: 60)
    PanelStickerRankMerge.append(ranked, to: &pagedRanking, limit: 60)
}
check(pagedRanking == fullRanking, "page-by-page ranking changed the top results")
let migrationRoot = directory.appendingPathComponent("migration", isDirectory: true)
let freshRoot = directory.appendingPathComponent("fresh", isDirectory: true)
let freshStore = PanelStickerAtomicPages(root: freshRoot)
try freshStore.publish(expected: nil) { emit in try emit(.data(largeWire)) }
let freshSnapshot = try freshStore.open()
check(DocumentStickerPageManifestParser.parse(freshSnapshot.manifest) != nil, "first v2 generation did not publish")
do {
    try freshStore.publish(expected: nil) { emit in try emit(.data(largeWire)) }
    fatalError("second first-generation publication replaced current")
} catch PanelStickerAtomicShardsError.conflict {}
let pinRoot = directory.appendingPathComponent("pinned", isDirectory: true)
let pinStore = PanelStickerAtomicPages(root: pinRoot)
try pinStore.publish(expected: nil) { try $0(.data(shard)) }
let pinIdentityStore = PanelStickerAtomicShards(root: pinRoot)
for revision in 0..<10 {
    let identity = try pinIdentityStore.currentIdentity()!
    let prepared = try pinStore.prepare(expected: identity) { try $0(.data(shard)) }
    let manifest = DocumentWire.decode(DocumentStickerPageManifest.self, data: DocumentStickerPageManifestParser.parse(prepared.snapshot.manifest)!)!
    try prepared.commit(retainPrevious: false, pin: manifest)
    let backupPath = pinRoot.appendingPathComponent("import-backup/page-00000").path
    let currentPath = pinRoot.appendingPathComponent("current/page-00000").path
    var backupInfo = stat()
    var currentInfo = stat()
    precondition(lstat(backupPath, &backupInfo) == 0 && lstat(currentPath, &currentInfo) == 0)
    check(backupInfo.st_ino != currentInfo.st_ino, "pinned import shares an inode with current")
    check(revision < 9 || FileManager.default.fileExists(atPath: backupPath), "pin rotation lost last import")
}
let pinBeforeWorker = try Data(contentsOf: pinRoot.appendingPathComponent("import-backup/page-00000"))
let afterImport = try pinStore.open()
let afterImportManifest = DocumentWire.decode(DocumentStickerPageManifest.self, data: DocumentStickerPageManifestParser.parse(afterImport.manifest)!)!
let workerIdentity = try afterImport.identity()
let workerStage = try pinStore.prepare(expected: workerIdentity) { try $0(.reference(afterImport, 0, afterImportManifest.pages[0])) }
try workerStage.commit(retainPrevious: false)
let corruptCurrent = open(pinRoot.appendingPathComponent("current/page-00000").path, O_RDWR)
var broken: UInt8 = 0
precondition(corruptCurrent >= 0 && pread(corruptCurrent, &broken, 1, 8) == 1)
broken ^= 1
precondition(pwrite(corruptCurrent, &broken, 1, 8) == 1)
close(corruptCurrent)
let pinAfterWorker = try Data(contentsOf: pinRoot.appendingPathComponent("import-backup/page-00000"))
check(pinAfterWorker == pinBeforeWorker, "worker update or corruption damaged pinned import")
let pinnedSnapshot = try pinStore.openRecovery(name: "import-backup")
let pinnedManifest = DocumentWire.decode(DocumentStickerPageManifest.self, data: DocumentStickerPageManifestParser.parse(pinnedSnapshot.manifest)!)!
let pinnedFile = try pinnedSnapshot.openPage(0)
check(DocumentStickerPageFileParser.parse(descriptor: pinnedFile.fileDescriptor, length: pinnedManifest.pages[0].length, digest: pinnedManifest.pages[0].digest, cancelled: { false }) != nil, "pinned import did not validate after corruption")
pinnedFile.closeFile()
let corruptIdentity = try pinIdentityStore.currentIdentity()!
let restoreStage = try pinStore.prepare(expected: corruptIdentity) { try $0(.data(pinAfterWorker)) }
let restoreManifest = DocumentWire.decode(DocumentStickerPageManifest.self, data: DocumentStickerPageManifestParser.parse(restoreStage.snapshot.manifest)!)!
try restoreStage.commit(retainPrevious: true, pin: restoreManifest)
let restoredSnapshot = try pinStore.open()
let restoredFile = try restoredSnapshot.openPage(0)
check(DocumentStickerPageFileParser.parse(descriptor: restoredFile.fileDescriptor, length: restoreManifest.pages[0].length, digest: restoreManifest.pages[0].digest, cancelled: { false }) != nil, "pinned import did not restore")
restoredFile.closeFile()
let interruptedRoot = directory.appendingPathComponent("interrupted-pin", isDirectory: true)
let interruptedStore = PanelStickerAtomicPages(root: interruptedRoot)
try interruptedStore.publish(expected: nil) { try $0(.data(shard)) }
let interruptedCurrent = try interruptedStore.open()
let interruptedIdentity = try interruptedCurrent.identity()
let interruptedStage = try interruptedStore.prepare(expected: interruptedIdentity) { try $0(.data(shard)) }
let interruptedManifest = DocumentWire.decode(DocumentStickerPageManifest.self, data: DocumentStickerPageManifestParser.parse(interruptedStage.snapshot.manifest)!)!
enum PinInterrupted: Error { case afterSwap }
do {
    try interruptedStage.commit(pin: interruptedManifest, afterCurrentPublication: { throw PinInterrupted.afterSwap })
    fatalError("post-swap interruption was not reported")
} catch PanelStickerAtomicShardsError.publishedButSyncFailed {}
let unfinishedName = ".pending-" + UUID().uuidString
let reclaimableName = ".pending-" + UUID().uuidString
for (name, marker) in [(unfinishedName, ".building"), (reclaimableName, ".reclaimable")] {
    let path = interruptedRoot.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    try Data([1]).write(to: path.appendingPathComponent(marker))
}
let interruptedCandidates = try PanelStickerAtomicShards(root: interruptedRoot).recoveryNames()
check(!interruptedCandidates.contains(unfinishedName) && !interruptedCandidates.contains(reclaimableName), "unfinished or reclaimable candidate was listed")
var validCandidateCount = 0
for candidate in interruptedCandidates {
    let candidateRoot = interruptedRoot.appendingPathComponent(candidate)
    guard let raw = try? Data(contentsOf: candidateRoot.appendingPathComponent("manifest")),
          let reply = DocumentStickerPageManifestParser.parse(raw),
          let manifest = DocumentWire.decode(DocumentStickerPageManifest.self, data: reply),
          let handle = try? FileHandle(forReadingFrom: candidateRoot.appendingPathComponent("page-00000")) else { continue }
    if DocumentStickerPageFileParser.parse(descriptor: handle.fileDescriptor, length: manifest.pages[0].length, digest: manifest.pages[0].digest, cancelled: { false }) != nil { validCandidateCount += 1 }
    handle.closeFile()
}
check(validCandidateCount == 2, "post-swap recovery did not retain both v2 candidates")
let legacyStore = PanelStickerAtomicShards(root: migrationRoot)
let legacySnapshot = try legacyStore.publish(changes: [position: shard], expected: nil)
let legacyIdentity = try legacySnapshot.identity()
let pageStore = PanelStickerAtomicPages(root: migrationRoot)
do {
    let stagedMigration = try pageStore.prepare(expected: legacyIdentity) { emit in
        try withoutActuallyEscaping(emit) { output in
            try PanelStickerPageUpdates.forEachPage(indexes: unevenIndexes, updates: updates, dimension: 0, modelRevision: 0) { page in
                switch page {
                case let .existing(position): try PanelStickerPagePartition.forEachPage(unevenIndexes[position]) { try output(.data($0)) }
                case let .data(bytes): try output(.data(bytes))
                }
            }
        }
    }
    check(DocumentStickerPageManifestParser.parse(stagedMigration.snapshot.manifest) != nil, "incremental v1 migration failed to prepare")
}
enum Interrupted: Error { case beforeSwap }
do {
    try pageStore.publish(expected: legacyIdentity, beforePublication: { throw Interrupted.beforeSwap }) { emit in try emit(.data(largeWire)) }
    fatalError("interrupted migration published")
} catch Interrupted.beforeSwap {}
let reopenedLegacy = try legacyStore.open()
check(reopenedLegacy != nil, "interrupted migration lost v1 current")
try pageStore.publish(expected: legacyIdentity) { emit in try emit(.data(largeWire)) }
let migratedSnapshot = try pageStore.open()
let migratedManifest = migratedSnapshot.manifest
let migrated = DocumentWire.decode(DocumentStickerPageManifest.self, data: DocumentStickerPageManifestParser.parse(migratedManifest)!)!
check(migrated.pages.count == 1 && migrated.pages[0].digest == largeDigest, "v2 manifest was not atomically published")
let migratedHandle = try migratedSnapshot.openPage(0)
check(DocumentStickerPageFileParser.parse(descriptor: migratedHandle.fileDescriptor, length: migrated.pages[0].length, digest: migrated.pages[0].digest, cancelled: { false })?.records.first?.tags.count == 192, "migrated page could not be reopened")
let leasedLegacy = try legacySnapshot.readShard(position)
check(leasedLegacy == shard, "migration destroyed leased v1 generation")
var oldPageInfo = stat()
precondition(fstat(migratedHandle.fileDescriptor, &oldPageInfo) == 0)
migratedHandle.closeFile()
let v2Identity = try legacyStore.currentIdentity()!
let abandoned = migrationRoot.appendingPathComponent(".pending-" + UUID().uuidString, isDirectory: true)
try FileManager.default.createDirectory(at: abandoned, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
try Data([1]).write(to: abandoned.appendingPathComponent(".building"))
try Data([1]).write(to: abandoned.appendingPathComponent("page-00000"))
let activeStage = migrationRoot.appendingPathComponent(".pending-" + UUID().uuidString, isDirectory: true)
try FileManager.default.createDirectory(at: activeStage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
try Data([1]).write(to: activeStage.appendingPathComponent(".building"))
let leasePath = activeStage.appendingPathComponent(".lease").path
let activeLease = open(leasePath, O_RDWR | O_CREAT | O_EXCL, 0o600)
precondition(activeLease >= 0 && flock(activeLease, LOCK_SH) == 0)
let cleanupRoot = open(migrationRoot.path, O_RDONLY | O_DIRECTORY)
precondition(cleanupRoot >= 0)
try PanelStickerAtomicShards.cleanAbandoned(cleanupRoot)
check(FileManager.default.fileExists(atPath: activeStage.path), "live v2 stage was cleaned")
precondition(flock(activeLease, LOCK_UN) == 0)
close(activeLease)
close(cleanupRoot)
let cleanupAgain = open(migrationRoot.path, O_RDONLY | O_DIRECTORY)
precondition(cleanupAgain >= 0)
try PanelStickerAtomicShards.cleanAbandoned(cleanupAgain)
check(!FileManager.default.fileExists(atPath: activeStage.path), "released v2 stage was not cleaned")
close(cleanupAgain)
try pageStore.publish(expected: v2Identity) { emit in
    try emit(.reference(migratedSnapshot, 0, migrated.pages[0]))
}
check(!FileManager.default.fileExists(atPath: abandoned.path), "abandoned v2 stage was not cleaned")
let reusedSnapshot = try pageStore.open()
let reusedHandle = try reusedSnapshot.openPage(0)
var reusedPageInfo = stat()
precondition(fstat(reusedHandle.fileDescriptor, &reusedPageInfo) == 0)
check(oldPageInfo.st_ino == reusedPageInfo.st_ino && oldPageInfo.st_dev == reusedPageInfo.st_dev, "unchanged page was rewritten")
reusedHandle.closeFile()
let sharedIdentity = try legacyStore.currentIdentity()!
let stagedA = try pageStore.prepare(expected: sharedIdentity) { emit in try emit(.reference(reusedSnapshot, 0, migrated.pages[0])) }
let stagedB = try pageStore.prepare(expected: sharedIdentity) { emit in try emit(.reference(reusedSnapshot, 0, migrated.pages[0])) }
let cancelledStage = try pageStore.prepare(expected: sharedIdentity) { emit in try emit(.reference(reusedSnapshot, 0, migrated.pages[0])) }
let workerPermit = PanelStickerWorkerWritePermit()
workerPermit.cancel()
do {
    try workerPermit.commit { try cancelledStage.commit() }
    fatalError("cancelled worker published its staged data")
} catch PanelStickerWorkerWriteError.cancelled {}
let currentAfterCancel = try legacyStore.currentIdentity()!
check(currentAfterCancel.inode == sharedIdentity.inode && currentAfterCancel.device == sharedIdentity.device, "cancelled worker changed the current generation")
let tamperPath = migrationRoot.appendingPathComponent("current/page-00000").path
let tamper = open(tamperPath, O_RDWR)
precondition(tamper >= 0)
var originalByte: UInt8 = 0
precondition(pread(tamper, &originalByte, 1, 64) == 1)
var changedByte = originalByte ^ 1
precondition(pwrite(tamper, &changedByte, 1, 64) == 1)
let changedHandle = try stagedA.snapshot.openPage(0)
check(DocumentStickerPageFileParser.parse(descriptor: changedHandle.fileDescriptor, length: migrated.pages[0].length, digest: migrated.pages[0].digest, cancelled: { false }) == nil, "same-size replacement passed staged XPC validation")
changedHandle.closeFile()
precondition(pwrite(tamper, &originalByte, 1, 64) == 1)
close(tamper)
let duringValidation = open(migrationRoot.path, O_RDONLY | O_DIRECTORY)
try PanelStickerAtomicShards.cleanAbandoned(duringValidation)
close(duringValidation)
let stagedHandle = try stagedA.snapshot.openPage(0)
check(DocumentStickerPageFileParser.parse(descriptor: stagedHandle.fileDescriptor, length: migrated.pages[0].length, digest: migrated.pages[0].digest, cancelled: { false }) != nil, "validation stage was cleaned during XPC")
stagedHandle.closeFile()
try stagedA.commit()
do {
    try stagedB.commit()
    fatalError("concurrent staged publication overwrote current")
} catch PanelStickerAtomicShardsError.conflict {}
let currentPageSnapshot = try pageStore.open()
let currentIdentity = try currentPageSnapshot.identity()
let pageUpdate = PanelStickerIndexUpdate(id: id, description: StickerDescription(captionPrimary: "new", captionEnglish: "new", tags: [], hasText: false), primaryLanguage: "en", timestamp: 9, primary: largeVector, english: largeVector)
let stagedUpdate = try pageStore.prepare(expected: currentIdentity) { emit in
    try withoutActuallyEscaping(emit) { output in
        try PanelStickerPageUpdates.forEachPage(indexes: [streamedLarge], updates: [pageUpdate], dimension: 2048, modelRevision: 1) { page in
            switch page {
            case let .existing(position): try output(.reference(currentPageSnapshot, position, migrated.pages[position]))
            case let .data(bytes): try output(.data(bytes))
            }
        }
    }
}
let updateManifest = DocumentWire.decode(DocumentStickerPageManifest.self, data: DocumentStickerPageManifestParser.parse(stagedUpdate.snapshot.manifest)!)!
let updateFile = try stagedUpdate.snapshot.openPage(0)
let verifiedUpdate = DocumentStickerPageFileParser.parse(descriptor: updateFile.fileDescriptor, length: updateManifest.pages[0].length, digest: updateManifest.pages[0].digest, cancelled: { false })!
check(verifiedUpdate.records.first?.captionEnglish == "new", "updated staging page failed validation")
updateFile.closeFile()
try stagedUpdate.commit(retainPrevious: false)
let beforeRebuild = try pageStore.open()
let reset = try pageStore.prepareEmpty(expected: beforeRebuild.identity())
let emptyManifest = DocumentWire.decode(DocumentStickerPageManifest.self, data: DocumentStickerPageManifestParser.parse(reset.snapshot.manifest)!)!
check(emptyManifest.pages.isEmpty, "rebuild must stage an empty index")
let beforeRebuildManifest = DocumentWire.decode(DocumentStickerPageManifest.self, data: DocumentStickerPageManifestParser.parse(beforeRebuild.manifest)!)!
try reset.commit(retainPrevious: false, preservePrevious: (beforeRebuild, beforeRebuildManifest))
let previousRebuild = try pageStore.openRecovery(name: "rebuild-backup")
check(previousRebuild.manifest == beforeRebuild.manifest, "rebuild did not preserve the previous index")
let afterRebuild = try pageStore.open()
let reopenedManifest = DocumentWire.decode(DocumentStickerPageManifest.self, data: DocumentStickerPageManifestParser.parse(afterRebuild.manifest)!)!
check(reopenedManifest.pages.isEmpty, "rebuild must publish the empty index")
do {
    _ = try pageStore.prepareEmpty(expected: beforeRebuild.identity())
    fatalError("rebuild accepted stale identity")
} catch PanelStickerAtomicShardsError.conflict {}
let rebuildRoot = migrationRoot.appendingPathComponent("rebuild-series", isDirectory: true)
let rebuildStore = PanelStickerAtomicPages(root: rebuildRoot)
try autoreleasepool {
    let staged = try rebuildStore.prepare(expected: nil) { try $0(.data(shard)) }
    let manifest = DocumentWire.decode(DocumentStickerPageManifest.self, data: DocumentStickerPageManifestParser.parse(staged.snapshot.manifest)!)!
    try staged.commit(retainPrevious: false, pin: manifest)
}
let rebuildPinned = try Data(contentsOf: rebuildRoot.appendingPathComponent("import-backup/page-00000"))
for _ in 0..<12 {
    try autoreleasepool {
        let current = try rebuildStore.open()
        let staged = try rebuildStore.prepareEmpty(expected: current.identity())
        let manifest = DocumentWire.decode(DocumentStickerPageManifest.self, data: DocumentStickerPageManifestParser.parse(current.manifest)!)!
        try staged.commit(retainPrevious: false, preservePrevious: (current, manifest))
    }
}
for _ in 0..<12 {
    try autoreleasepool {
        let current = try rebuildStore.open()
        let staged = try rebuildStore.prepare(expected: current.identity()) { emit in
            try emit(.data(rebuildPinned))
        }
        try staged.commit(retainPrevious: false)
    }
}
let rebuildBackup = try rebuildStore.openRecovery(name: "rebuild-backup")
let rebuildBackupFile = try rebuildBackup.openPage(0)
check(rebuildBackupFile.readDataToEndOfFile() == rebuildPinned, "repeated empty rebuild lost the previous index")
rebuildBackupFile.closeFile()
let partialCurrent = try rebuildStore.open()
let partialStage = try rebuildStore.prepare(expected: partialCurrent.identity()) { try $0(.data(largeWire)) }
try partialStage.commit(retainPrevious: false)
let partialSnapshot = try rebuildStore.open()
let partialManifest = DocumentWire.decode(DocumentStickerPageManifest.self, data: DocumentStickerPageManifestParser.parse(partialSnapshot.manifest)!)!
let secondRebuild = try rebuildStore.prepareEmpty(expected: partialSnapshot.identity())
try secondRebuild.commit(retainPrevious: false, preservePrevious: (partialSnapshot, partialManifest))
let fullBackup = try rebuildStore.openRecovery(name: "rebuild-backup")
let fullBackupFile = try fullBackup.openPage(0)
check(fullBackupFile.readDataToEndOfFile() == rebuildPinned, "partial rebuild replaced original full backup")
fullBackupFile.closeFile()
let restorePartialTest = try rebuildStore.open()
let restorePartialStage = try rebuildStore.prepare(expected: restorePartialTest.identity()) { try $0(.data(rebuildPinned)) }
try restorePartialStage.commit(retainPrevious: false)
for _ in 0..<12 {
    try autoreleasepool {
        let current = try rebuildStore.open()
        let manifest = DocumentWire.decode(DocumentStickerPageManifest.self, data: DocumentStickerPageManifestParser.parse(current.manifest)!)!
        let staged = try rebuildStore.prepareEmpty(expected: current.identity())
        try staged.commit(retainPrevious: false, preservePrevious: (current, manifest))
        let empty = try rebuildStore.open()
        let restored = try rebuildStore.prepare(expected: empty.identity()) { try $0(.data(rebuildPinned)) }
        try restored.commit(retainPrevious: false)
    }
}
let cancelCurrent = try rebuildStore.open()
let cancelManifest = DocumentWire.decode(DocumentStickerPageManifest.self, data: DocumentStickerPageManifestParser.parse(cancelCurrent.manifest)!)!
let cancelStage = try rebuildStore.prepareEmpty(expected: cancelCurrent.identity())
do {
    try cancelStage.commit(retainPrevious: false, preservePrevious: (cancelCurrent, cancelManifest), beforePublication: { throw Interrupted.beforeSwap })
    fatalError("cancelled rebuild was published")
} catch Interrupted.beforeSwap {}
let afterCancel = try rebuildStore.open()
check(afterCancel.manifest == cancelCurrent.manifest, "cancelled rebuild changed current")
let corruptedRoot = migrationRoot.appendingPathComponent("corrupted-rebuild", isDirectory: true)
let corruptedStore = PanelStickerAtomicPages(root: corruptedRoot)
try corruptedStore.publish(expected: nil) { try $0(.data(shard)) }
let corruptedSnapshot = try corruptedStore.open()
let corruptedManifest = DocumentWire.decode(DocumentStickerPageManifest.self, data: DocumentStickerPageManifestParser.parse(corruptedSnapshot.manifest)!)!
let corruptedFD = open(corruptedRoot.appendingPathComponent("current/page-00000").path, O_RDWR)
var corruptedByte: UInt8 = 0
precondition(corruptedFD >= 0 && pread(corruptedFD, &corruptedByte, 1, 8) == 1)
corruptedByte ^= 1
precondition(pwrite(corruptedFD, &corruptedByte, 1, 8) == 1)
close(corruptedFD)
let corruptedStage = try corruptedStore.prepareEmpty(expected: corruptedSnapshot.identity())
do {
    try corruptedStage.commit(retainPrevious: false, preservePrevious: (corruptedSnapshot, corruptedManifest))
    fatalError("corrupted previous index accepted")
} catch PanelStickerAtomicShardsError.invalid {}
let afterCorruption = try corruptedStore.open()
check(afterCorruption.manifest == corruptedSnapshot.manifest, "failed backup changed current")
let rebuildPinnedAfter = try Data(contentsOf: rebuildRoot.appendingPathComponent("import-backup/page-00000"))
check(rebuildPinned == rebuildPinnedAfter, "rebuild series damaged pinned import")
let jsonlBackupRoot = migrationRoot.appendingPathComponent("jsonl-backup", isDirectory: true)
let jsonlBackupStore = PanelStickerAtomicPages(root: jsonlBackupRoot)
try jsonlBackupStore.publish(expected: nil) { try $0(.data(shard)) }
let beforeJSONL = try jsonlBackupStore.open()
let beforeJSONLManifest = DocumentWire.decode(DocumentStickerPageManifest.self, data: DocumentStickerPageManifestParser.parse(beforeJSONL.manifest)!)!
let afterJSONL = try jsonlBackupStore.prepare(expected: beforeJSONL.identity()) { try $0(.data(largeWire)) }
do {
    try afterJSONL.commit(retainPrevious: false, preservePrevious: (beforeJSONL, beforeJSONLManifest), afterCurrentPublication: { throw PinInterrupted.afterSwap })
    fatalError("interrupted JSONL publication was reported successful")
} catch PanelStickerAtomicShardsError.publishedButSyncFailed {}
let jsonlRecovery = try jsonlBackupStore.openRecovery(name: "rebuild-backup")
let originalFile = try jsonlRecovery.openPage(0)
check(originalFile.readDataToEndOfFile() == shard, "interrupted JSONL publication lost the original index")
originalFile.closeFile()
let seriesRoot = migrationRoot.appendingPathComponent("partial-full-partial", isDirectory: true)
let seriesPages = PanelStickerAtomicPages(root: seriesRoot)
let seriesShards = PanelStickerAtomicShards(root: seriesRoot)
try seriesPages.publish(expected: nil) { try $0(.data(largeWire)) }
for value in [rebuildPinned, largeWire] {
    try autoreleasepool {
        let current = try seriesPages.open()
        let manifest = DocumentWire.decode(DocumentStickerPageManifest.self, data: DocumentStickerPageManifestParser.parse(current.manifest)!)!
        let reset = try seriesPages.prepareEmpty(expected: current.identity())
        try reset.commit(retainPrevious: false, preservePrevious: (current, manifest))
        let empty = try seriesPages.open()
        try seriesPages.publish(expected: empty.identity(), retainPrevious: false) { try $0(.data(value)) }
    }
}
let seriesCurrent = try seriesPages.open()
let seriesManifest = DocumentWire.decode(DocumentStickerPageManifest.self, data: DocumentStickerPageManifestParser.parse(seriesCurrent.manifest)!)!
let seriesReset = try seriesPages.prepareEmpty(expected: seriesCurrent.identity())
try seriesReset.commit(retainPrevious: false, preservePrevious: (seriesCurrent, seriesManifest))
let seriesNames = try seriesShards.recoveryNames().filter { $0.hasPrefix(".rebuild-") }
var foundFull = false
for name in seriesNames {
    let snapshot = try seriesPages.openRecovery(name: name)
    let page = try snapshot.openPage(0)
    foundFull = foundFull || page.readDataToEndOfFile() == rebuildPinned
    page.closeFile()
}
check(foundFull, "partial-full-partial rebuild lost the full generation")
let toDelete = seriesNames[0]
let retainedLease = try seriesPages.openRecovery(name: toDelete)
do {
    try seriesShards.deleteRebuildRecovery(name: toDelete)
    fatalError("deleted a leased generation")
} catch PanelStickerAtomicShardsError.busy {}
let disposableName = seriesNames[1]
try seriesShards.deleteRebuildRecovery(name: disposableName)
let remaining = try seriesShards.recoveryNames()
check(!remaining.contains(disposableName) && remaining.contains(toDelete), "deleting a generation affected another backup")
do {
    try seriesShards.deleteRebuildRecovery(name: "import-backup")
    fatalError("deleted protected import backup")
} catch PanelStickerAtomicShardsError.invalid {}
let seriesEmpty = try seriesPages.open()
try seriesPages.publish(expected: seriesEmpty.identity(), retainPrevious: false) { try $0(.data(rebuildPinned)) }
let seriesFilled = try seriesPages.open()
let seriesFilledManifest = DocumentWire.decode(DocumentStickerPageManifest.self, data: DocumentStickerPageManifestParser.parse(seriesFilled.manifest)!)!
let anotherReset = try seriesPages.prepareEmpty(expected: seriesFilled.identity())
try anotherReset.commit(retainPrevious: false, preservePrevious: (seriesFilled, seriesFilledManifest))
let postResetNames = try seriesShards.recoveryNames().filter { $0.hasPrefix(".rebuild-") && $0 != toDelete }
let interruptedDelete = postResetNames[0]
do {
    try seriesShards.deleteRebuildRecovery(name: interruptedDelete, afterMark: { throw Interrupted.beforeSwap })
    fatalError("interrupted deletion completed")
} catch Interrupted.beforeSwap {}
check(FileManager.default.fileExists(atPath: seriesRoot.appendingPathComponent(interruptedDelete).path), "interruption did not leave a recoverable cleanup marker")
let seriesRootFD = open(seriesRoot.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
check(seriesRootFD >= 0, "could not open test root")
do {
    try PanelStickerAtomicShards.cleanAbandoned(seriesRootFD, afterRebuildRename: { throw Interrupted.beforeSwap })
    fatalError("recovery did not stop at the second interruption")
} catch Interrupted.beforeSwap {}
close(seriesRootFD)
let recoveryDeletes = try FileManager.default.contentsOfDirectory(atPath: seriesRoot.path).filter { $0.hasPrefix(".deleting-") }
check(recoveryDeletes.count == 1, "recovery did not persist deletion intent")
let recoveryDeleteURL = seriesRoot.appendingPathComponent(recoveryDeletes[0], isDirectory: true)
check(unlink(recoveryDeleteURL.appendingPathComponent(".lease").path) == 0, "could not simulate interrupted recovery lease cleanup")
check(unlink(recoveryDeleteURL.appendingPathComponent(".reclaimable").path) == 0, "could not simulate interrupted recovery marker cleanup")
let afterInterruptedDelete = try seriesPages.open()
_ = try seriesPages.prepareEmpty(expected: afterInterruptedDelete.identity())
check(!FileManager.default.fileExists(atPath: seriesRoot.appendingPathComponent(interruptedDelete).path), "marked deletion was not completed on next prepare")
check(!FileManager.default.fileExists(atPath: recoveryDeleteURL.path), "twice-interrupted deletion was not completed")
let afterCleanup = try seriesShards.recoveryNames()
check(afterCleanup.contains(toDelete), "cleanup removed an unrelated generation")
let postCleanupCurrent = try seriesPages.open()
try seriesPages.publish(expected: postCleanupCurrent.identity(), retainPrevious: false) { try $0(.data(rebuildPinned)) }
let nextFilled = try seriesPages.open()
let nextManifest = DocumentWire.decode(DocumentStickerPageManifest.self, data: DocumentStickerPageManifestParser.parse(nextFilled.manifest)!)!
let nextReset = try seriesPages.prepareEmpty(expected: nextFilled.identity())
try nextReset.commit(retainPrevious: false, preservePrevious: (nextFilled, nextManifest))
let beforeFinalInterruption = try seriesShards.recoveryNames().filter { $0.hasPrefix(".rebuild-") && $0 != toDelete }
do {
    try seriesShards.deleteRebuildRecovery(name: beforeFinalInterruption[0], afterRename: { throw Interrupted.beforeSwap })
    fatalError("interrupted renamed deletion completed")
} catch Interrupted.beforeSwap {}
let deletingNames = try FileManager.default.contentsOfDirectory(atPath: seriesRoot.path).filter { $0.hasPrefix(".deleting-") }
check(deletingNames.count == 1, "interrupted deletion lost its durable intent")
let deletingURL = seriesRoot.appendingPathComponent(deletingNames[0], isDirectory: true)
check(unlink(deletingURL.appendingPathComponent(".lease").path) == 0, "could not simulate partial cleanup")
check(unlink(deletingURL.appendingPathComponent(".reclaimable").path) == 0, "could not simulate final cleanup boundary")
let afterFinalInterruption = try seriesPages.open()
_ = try seriesPages.prepareEmpty(expected: afterFinalInterruption.identity())
check(!FileManager.default.fileExists(atPath: deletingURL.path), "renamed deletion was not completed after losing marker and lease")
let afterFinalCleanup = try seriesShards.recoveryNames()
check(afterFinalCleanup.contains(toDelete), "final cleanup removed another backup")
let limitRoot = migrationRoot.appendingPathComponent("rebuild-limit", isDirectory: true)
let limitPages = PanelStickerAtomicPages(root: limitRoot)
try limitPages.publish(expected: nil) { try $0(.data(shard)) }
for _ in 0..<64 {
    try FileManager.default.createDirectory(at: limitRoot.appendingPathComponent(".rebuild-" + UUID().uuidString), withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
}
let limitCurrent = try limitPages.open()
let limitManifest = DocumentWire.decode(DocumentStickerPageManifest.self, data: DocumentStickerPageManifestParser.parse(limitCurrent.manifest)!)!
let limitReset = try limitPages.prepareEmpty(expected: limitCurrent.identity())
do {
    try limitReset.commit(retainPrevious: false, preservePrevious: (limitCurrent, limitManifest))
    fatalError("rebuild exceeded backup limit")
} catch PanelStickerAtomicShardsError.rebuildBackupLimit {}
let afterLimit = try limitPages.open()
check(afterLimit.manifest == limitCurrent.manifest, "rebuild limit changed the current index")
do {
    try pageStore.publish(expected: legacyIdentity) { emit in try emit(.data(largeWire)) }
    fatalError("stale migration overwrote current")
} catch PanelStickerAtomicShardsError.conflict {}
check(streamLarge({ _, part in part }, stopBefore: 1) == nil, "cancelled stream returned an index")
check(streamLarge { number, part in
    guard number == 1 else { return part }
    var damaged = part
    damaged[0] ^= 1
    return damaged
} == nil, "corrupt stream accepted")
let missingPartStream = DocumentStickerStreamAccumulator(length: largeWire.count, digest: largeDigest)!
check(missingPartStream.append(largeWire.prefix(DocumentStickerStreamAccumulator.maximumChunkBytes)), "first part rejected")
check(missingPartStream.finish() == nil, "missing stream part accepted")
check(streamLarge { _, part in part } != nil, "retry after cancellation failed")
do {
    _ = try store.publish(changes: [position: largeWire], expected: wrong)
    fatalError("v1 shard size limit unexpectedly changed")
} catch PanelStickerAtomicShardsError.tooLarge {}

let path = directory.appendingPathComponent("current/00").path
precondition(unlink(path) == 0)
do { _ = try store.open(); fatalError("missing shard file accepted") } catch PanelStickerAtomicShardsError.io {}
print("sticker shard parser checks passed")

let recoveryGate = PanelStickerRecoveryGate()
var recoveryEvents: [String] = []
var recoveryResults: [String] = []
func recoveryCompletion(_ value: Result<[String], Error>) {
    switch value {
    case let .success(names): recoveryResults.append(names.joined(separator: ","))
    case .failure: recoveryResults.append("error")
    }
}
func startRecovery(_ completion: @escaping PanelStickerRecoveryGate.Completion) {
    recoveryEvents.append("recovery")
    completion(.success(["backup"]))
}
recoveryGate.request(recoveryCompletion, start: startRecovery)
recoveryEvents.append("search")
recoveryEvents.append("rebuild-busy")
check(recoveryResults.isEmpty && recoveryEvents == ["search", "rebuild-busy"], "recovery started before initial load")
recoveryGate.finishLoading(start: startRecovery)
check(recoveryEvents == ["search", "rebuild-busy", "recovery"] && recoveryResults == ["backup"], "recovery was not resumed after initial load")
recoveryGate.finishLoading(start: startRecovery)
check(recoveryResults == ["backup"], "recovery completed twice")
recoveryGate.beginLoading()
recoveryGate.request(recoveryCompletion, start: startRecovery)
recoveryGate.finishLoading { completion in completion(.failure(PanelStickerAtomicShardsError.invalid)) }
check(recoveryResults == ["backup", "error"], "recovery error was not delivered")
recoveryGate.beginLoading()
recoveryGate.request(recoveryCompletion, start: startRecovery)
recoveryGate.cancel { $0(.failure(PanelStickerAtomicShardsError.unavailable)) }
recoveryGate.finishLoading(start: startRecovery)
check(recoveryResults == ["backup", "error", "error"], "cancelled recovery completed twice")
