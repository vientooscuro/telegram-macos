import AppKit
import Darwin
import Foundation
import SwiftSignalKit

func check(_ condition: @autoclosure () -> Bool, _ text: String) { if !condition() { fatalError(text) } }
let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
defer { try? FileManager.default.removeItem(at: root) }
let context = CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
let image = context.makeImage()!
let exporter = PanelStickerFrameExporter()
func files(_ ids: [Int64]) -> [TelegramMediaFile] { ids.map { TelegramMediaFile(fileId: FakeMediaId(namespace: 1, id: $0)) } }
func run(_ directory: URL, _ ids: [Int64], using exporter: PanelStickerFrameExporter = exporter, render: @escaping (TelegramMediaFile) -> Signal<CGImage?, NoError> = { _ in .single(image) }) -> (Bool, PanelStickerFrameExportState) {
    var result: (Bool, PanelStickerFrameExportState)?
    exporter.start(directory: directory, collection: .single(.init(files: files(ids), mayBeTruncated: false)), renderFrame: render, completion: { result = ($0, $1) })
    let deadline = Date().addingTimeInterval(5)
    while result == nil && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.005)) }
    check(result != nil, "export timed out")
    return result!
}
let container = root.appendingPathComponent("export")
let first = run(container, [1, 2])
check(first.0 && first.1.rendered == 2, "initial export failed")
let frames = URL(fileURLWithPath: first.1.directory!)
var calls: [Int64] = []
let repeated = run(container, [1, 2]) { file in calls.append(file.fileId.id); return .single(image) }
check(repeated.0 && calls.isEmpty && repeated.1.directory == frames.path, "repeat did not reuse frames")
let changed = run(container, [2, 3]) { file in calls.append(file.fileId.id); return .single(image) }
check(changed.0 && changed.1.directory == frames.path && calls == [3], "changed collection failed")
check(!FileManager.default.fileExists(atPath: frames.appendingPathComponent("1_1.png").path), "obsolete owned frame remains")
for value in 4..<134 {
    let state = run(container, [2, Int64(value)])
    check(state.0 && state.1.directory == frames.path, "repeated updates failed")
}
let manifest = try JSONDecoder().decode([String].self, from: Data(contentsOf: frames.appendingPathComponent("manifest.json")))
check(manifest == ["1_2", "1_133"], "last manifest mismatch")
let unknown = frames.appendingPathComponent("foreign.txt")
let foreign = Data("foreign".utf8)
try foreign.write(to: unknown)
let owned = frames.appendingPathComponent("1_133.png")
let altered = Data("modified".utf8)
try altered.write(to: owned, options: .atomic)
let conflict = run(container, [2, 134])
check(!conflict.0 && conflict.1.externalConflict, "modified file did not report conflict")
let ownedAfter = try Data(contentsOf: owned)
let unknownAfter = try Data(contentsOf: unknown)
check(ownedAfter == altered && unknownAfter == foreign, "foreign data changed")
let external = root.appendingPathComponent("external")
try foreign.write(to: external)
let symlinkContainer = root.appendingPathComponent("symlink")
let symlinkResult = run(symlinkContainer, [1]) { _ in
    try! FileManager.default.createSymbolicLink(at: symlinkContainer.appendingPathComponent("frames/1_1.png"), withDestinationURL: external)
    return .single(image)
}
check(!symlinkResult.0 && symlinkResult.1.externalConflict, "symlink was accepted")
let externalAfter = try Data(contentsOf: external)
check(externalAfter == foreign, "symlink target changed")
let bootstrap = root.appendingPathComponent("bootstrap")
let bootstrapFrames = bootstrap.appendingPathComponent("frames")
try FileManager.default.createDirectory(at: bootstrapFrames, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
let journal = try JSONSerialization.data(withJSONObject: ["old": [], "new": ["1_1"]], options: [.sortedKeys])
try journal.write(to: bootstrapFrames.appendingPathComponent(".telegram-sticker-transition"))
try JSONEncoder().encode(["1_1"]).write(to: bootstrapFrames.appendingPathComponent("manifest.json"))
let recoveredBootstrap = run(bootstrap, [1])
check(recoveredBootstrap.0, "bootstrap crash did not recover")
let transition = root.appendingPathComponent("transition")
let transitionInitial = run(transition, [1])
check(transitionInitial.0, "transition setup failed")
let transitionFrames = URL(fileURLWithPath: transitionInitial.1.directory!)
let transitionJournal = try JSONSerialization.data(withJSONObject: ["old": ["1_1"], "new": ["1_1", "1_2"]], options: [.sortedKeys])
try transitionJournal.write(to: transitionFrames.appendingPathComponent(".telegram-sticker-transition"))
try JSONEncoder().encode(["1_1", "1_2"]).write(to: transitionFrames.appendingPathComponent("manifest.json"), options: .atomic)
let recoveredTransition = run(transition, [1, 3])
check(recoveredTransition.0, "transition crash followed by changed collection did not recover")
let checksum = transitionFrames.appendingPathComponent("1_1.png.sha256")
try FileManager.default.removeItem(at: transitionFrames.appendingPathComponent("1_1.png"))
try Data(repeating: 7, count: 32).write(to: checksum, options: .atomic)
let orphanConflict = run(transition, [1, 3])
check(!orphanConflict.0 && orphanConflict.1.externalConflict, "foreign checksum was accepted")
let orphanContainer = root.appendingPathComponent("orphan-owned")
let orphanInitial = run(orphanContainer, [1])
check(orphanInitial.0, "orphan setup failed")
let orphanFrames = URL(fileURLWithPath: orphanInitial.1.directory!)
let orphanChecksum = try Data(contentsOf: orphanFrames.appendingPathComponent("1_1.png.sha256"))
try FileManager.default.removeItem(at: orphanFrames.appendingPathComponent("1_1.png"))
struct TestFrameIntent: Codable { let id: String; let checksums: [Data] }
let orphanIntent = try JSONEncoder().encode(TestFrameIntent(id: "1_1", checksums: [orphanChecksum]))
try orphanIntent.write(to: orphanFrames.appendingPathComponent(".telegram-sticker-frame"))
let otherContext = CGContext(data: nil, width: 3, height: 3, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
let otherImage = otherContext.makeImage()!
check(run(orphanContainer, [1], render: { _ in .single(otherImage) }).0, "owned orphan checksum did not recover with different frame")
check(!FileManager.default.fileExists(atPath: orphanFrames.appendingPathComponent(".telegram-sticker-frame").path), "frame journal remains after recovery")
let nilContainer = root.appendingPathComponent("nil-pending")
let nilInitial = run(nilContainer, [1, 2])
check(nilInitial.0, "nil pending setup failed")
let nilFrames = URL(fileURLWithPath: nilInitial.1.directory!)
let nilChecksum = try Data(contentsOf: nilFrames.appendingPathComponent("1_1.png.sha256"))
try FileManager.default.removeItem(at: nilFrames.appendingPathComponent("1_1.png"))
try JSONEncoder().encode(TestFrameIntent(id: "1_1", checksums: [nilChecksum])).write(to: nilFrames.appendingPathComponent(".telegram-sticker-frame"))
let nilResult = run(nilContainer, [1, 2]) { file in .single(file.fileId.id == 1 ? nil : image) }
check(nilResult.0 && nilResult.1.missing == 1 && nilResult.1.rendered == 1, "unavailable pending frame blocked other work")
check(!FileManager.default.fileExists(atPath: nilFrames.appendingPathComponent(".telegram-sticker-frame").path), "unavailable frame journal remains")
let temporaryContainer = root.appendingPathComponent("temporary-crash")
let temporaryFrames = temporaryContainer.appendingPathComponent("frames")
try FileManager.default.createDirectory(at: temporaryFrames, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
let markedName = ".telegram-sticker-temporary-" + UUID().uuidString
let unmarkedName = ".telegram-sticker-temporary-" + UUID().uuidString
let markedPath = temporaryFrames.appendingPathComponent(markedName)
let unmarkedPath = temporaryFrames.appendingPathComponent(unmarkedName)
let markedFD = Darwin.open(markedPath.path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
let markedBytes = Data(markedName.utf8)
let marking = markedBytes.withUnsafeBytes { fsetxattr(markedFD, "com.telegram.sticker-export.temporary", $0.baseAddress, $0.count, 0, 0) }
check(markedFD >= 0 && marking == 0, "temporary marking failed")
close(markedFD)
try foreign.write(to: unmarkedPath)
check(run(temporaryContainer, [1]).0, "bootstrap with temporary file failed")
check(!FileManager.default.fileExists(atPath: markedPath.path), "marked temporary was not removed")
let unmarkedAfter = try Data(contentsOf: unmarkedPath)
check(unmarkedAfter == foreign, "unknown temporary was changed")
let swapContainer = root.appendingPathComponent("swap")
try FileManager.default.createDirectory(at: swapContainer, withIntermediateDirectories: true)
let swapFile = swapContainer.appendingPathComponent("manifest.json")
let displacedFile = swapContainer.appendingPathComponent("displaced")
try Data("original".utf8).write(to: swapFile)
let swapFD = Darwin.open(swapContainer.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
check(swapFD >= 0, "swap test could not open directory")
let replacement = Data("foreign replacement".utf8)
let swapResult = PanelStickerFrameExporter.testReplace(directory: swapFD, name: "manifest.json", data: Data("ours".utf8)) {
    try! FileManager.default.moveItem(at: swapFile, to: displacedFile)
    try! replacement.write(to: swapFile)
}
close(swapFD)
check(!swapResult, "swap conflict was accepted")
let swapAfter = try Data(contentsOf: swapFile)
let displacedAfter = try Data(contentsOf: displacedFile)
check(swapAfter == replacement && displacedAfter == Data("original".utf8), "swap conflict lost a file")
let stageCrash = root.appendingPathComponent("stage-crash")
let stageInitial = run(stageCrash, [1])
check(stageInitial.0, "stage setup failed")
let stageFrames = URL(fileURLWithPath: stageInitial.1.directory!)
let stageNames = try FileManager.default.contentsOfDirectory(atPath: stageFrames.path).filter { $0.hasPrefix(".telegram-sticker-staging-") }
check(stageNames.count == 1, "private staging was not created")
let stageRoot = stageFrames.appendingPathComponent(stageNames[0])
let operationName = "op-" + UUID().uuidString
let operation = stageRoot.appendingPathComponent(operationName)
try FileManager.default.createDirectory(at: operation, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
try Data(operationName.utf8).write(to: operation.appendingPathComponent("receipt"))
try Data("partial frame".utf8).write(to: operation.appendingPathComponent("data"))
struct TestStagingIdentity: Codable { let device: UInt64; let inode: UInt64 }
var stagedDataInfo = stat()
check(lstat(operation.appendingPathComponent("data").path, &stagedDataInfo) == 0, "staged data stat failed")
try JSONEncoder().encode(TestStagingIdentity(device: UInt64(stagedDataInfo.st_dev), inode: UInt64(stagedDataInfo.st_ino))).write(to: operation.appendingPathComponent("identity"))
check(run(stageCrash, [1]).0, "unmarked staged crash prevented retry")
check(!FileManager.default.fileExists(atPath: operation.path), "verified staging operation was not cleaned")
let foreignOperationName = "op-" + UUID().uuidString
let foreignOperation = stageRoot.appendingPathComponent(foreignOperationName)
try FileManager.default.createDirectory(at: foreignOperation, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
try Data(foreignOperationName.utf8).write(to: foreignOperation.appendingPathComponent("receipt"))
let foreignStaging = foreignOperation.appendingPathComponent("data")
let foreignStagingBytes = Data("foreign during receipt-open window".utf8)
try foreignStagingBytes.write(to: foreignStaging)
check(run(stageCrash, [1]).0, "unverified staging data blocked retry")
let preservedForeignStaging = try Data(contentsOf: foreignStaging)
check(preservedForeignStaging == foreignStagingBytes, "unverified staging data was deleted")
let ownerCrash = root.appendingPathComponent("owner-crash")
let ownerFrames = ownerCrash.appendingPathComponent("frames")
let incompleteStage = ownerFrames.appendingPathComponent(".telegram-sticker-staging-" + UUID().uuidString)
try FileManager.default.createDirectory(at: incompleteStage, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
let incompleteOwner = incompleteStage.appendingPathComponent(".owner")
let incompleteData = Data("telegram-".utf8)
try incompleteData.write(to: incompleteOwner)
check(run(ownerCrash, [1]).0, "incomplete staging marker blocked retry")
let preservedIncomplete = try Data(contentsOf: incompleteOwner)
check(preservedIncomplete == incompleteData, "unverified staging marker was changed")
let swapCrash = root.appendingPathComponent("swap-crash")
let swapInitial = run(swapCrash, [1])
check(swapInitial.0, "swap setup failed")
let swapFrames = URL(fileURLWithPath: swapInitial.1.directory!)
let swapDirectory = Darwin.open(swapFrames.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
let swapTempName = ".telegram-sticker-update-" + UUID().uuidString
let swapTemp = swapFrames.appendingPathComponent(swapTempName)
try JSONEncoder().encode(["1_1", "1_2"]).write(to: swapTemp)
var originalStat = stat()
var stagedStat = stat()
check(fstatat(swapDirectory, "manifest.json", &originalStat, AT_SYMLINK_NOFOLLOW) == 0 && fstatat(swapDirectory, swapTempName, &stagedStat, AT_SYMLINK_NOFOLLOW) == 0, "swap stat failed")
struct TestSwapIntent: Codable { let name: String; let temporary: String; let originalDevice: UInt64; let originalInode: UInt64; let stagedDevice: UInt64; let stagedInode: UInt64 }
let swapIntent = TestSwapIntent(name: "manifest.json", temporary: swapTempName, originalDevice: UInt64(originalStat.st_dev), originalInode: UInt64(originalStat.st_ino), stagedDevice: UInt64(stagedStat.st_dev), stagedInode: UInt64(stagedStat.st_ino))
let swapJournal = swapFrames.appendingPathComponent(".telegram-sticker-swap-" + UUID().uuidString)
try JSONEncoder().encode(swapIntent).write(to: swapJournal)
let swapTransition = try JSONSerialization.data(withJSONObject: ["old": ["1_1"], "new": ["1_1", "1_2"]])
try swapTransition.write(to: swapFrames.appendingPathComponent(".telegram-sticker-transition"))
check(renameatx_np(swapDirectory, swapTempName, swapDirectory, "manifest.json", UInt32(RENAME_SWAP)) == 0, "swap simulation failed")
close(swapDirectory)
check(run(swapCrash, [1, 2]).0, "crash after swap was not recovered")
check(!FileManager.default.fileExists(atPath: swapTemp.path) && !FileManager.default.fileExists(atPath: swapJournal.path), "displaced inode or swap journal remains")
let limited = PanelStickerFrameExporter(storageLimit: 100)
var limitedResult: (Bool, PanelStickerFrameExportState)?
limited.start(directory: root.appendingPathComponent("limit"), collection: .single(.init(files: files([1]), mayBeTruncated: false)), renderFrame: { _ in .single(image) }, completion: { limitedResult = ($0, $1) })
let deadline = Date().addingTimeInterval(5)
while limitedResult == nil && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.005)) }
check(limitedResult?.0 == false && limitedResult?.1.storageLimitReached == true, "limit not reported")
let fullContainer = root.appendingPathComponent("full")
let initialFull = run(fullContainer, [1])
check(initialFull.0, "full test setup failed")
let fullFrames = URL(fileURLWithPath: initialFull.1.directory!)
let fullNames = try FileManager.default.contentsOfDirectory(atPath: fullFrames.path)
let fullSize = try fullNames.reduce(Int64(0)) { total, name in
    let attributes = try FileManager.default.attributesOfItem(atPath: fullFrames.appendingPathComponent(name).path)
    return total + ((attributes[.size] as? NSNumber)?.int64Value ?? 0)
}
let fullExporter = PanelStickerFrameExporter(storageLimit: fullSize)
let changedFull = run(fullContainer, [2], using: fullExporter)
check(changedFull.0, "full storage could not reclaim owned frame")
let sparsePath = fullFrames.appendingPathComponent("foreign-sparse")
let sparseFD = Darwin.open(sparsePath.path, O_CREAT | O_WRONLY | O_EXCL, 0o600)
check(sparseFD >= 0 && ftruncate(sparseFD, 1_099_511_627_776) == 0, "could not create sparse test file")
close(sparseFD)
let sparseResult = run(fullContainer, [2], using: fullExporter)
check(!sparseResult.0 && sparseResult.1.storageLimitReached, "sparse file did not stop budget safely")
let sharedGate = PanelStickerProcessingGate()
let gateExporter = PanelStickerFrameExporter(processingGate: sharedGate)
let callbackQueue = DispatchQueue(label: "sticker.test.gate")
let acquired = DispatchSemaphore(value: 0)
var held: PanelStickerProcessingGate.Lease?
let gateRequest = sharedGate.acquire(primary: true, callbackQueue: callbackQueue) { lease in held = lease; acquired.signal() }
check(acquired.wait(timeout: .now() + 5) == .success, "worker did not acquire gate")
let exportStarted = DispatchSemaphore(value: 0)
var cancelled: (Bool, PanelStickerFrameExportState)?
gateExporter.start(directory: root.appendingPathComponent("gate"), collection: .single(.init(files: files([1]), mayBeTruncated: false)), renderFrame: { _ in
    exportStarted.signal()
    return Signal { _ in ActionDisposable {} }
}, completion: { cancelled = ($0, $1) })
check(exportStarted.wait(timeout: .now() + 0.2) == .timedOut, "export overlapped worker")
held?.release()
check(exportStarted.wait(timeout: .now() + 5) == .success, "export did not begin")
let resumed = DispatchSemaphore(value: 0)
let resumeRequest = sharedGate.acquire(primary: true, callbackQueue: callbackQueue) { lease in lease.release(); resumed.signal() }
check(resumed.wait(timeout: .now() + 0.2) == .timedOut, "worker overlapped export")
gateExporter.cancel()
check(resumed.wait(timeout: .now() + 5) == .success, "worker did not resume")
let cancelledDeadline = Date().addingTimeInterval(5)
while cancelled == nil && Date() < cancelledDeadline { RunLoop.current.run(until: Date().addingTimeInterval(0.005)) }
check(cancelled?.1.cancelled == true, "export cancellation failed")
let postCancel = run(root.appendingPathComponent("gate"), [1], using: gateExporter)
check(postCancel.0, "export did not resume after cancellation")
let afterSuccess = DispatchSemaphore(value: 0)
let successRequest = sharedGate.acquire(primary: true, callbackQueue: callbackQueue) { lease in lease.release(); afterSuccess.signal() }
check(afterSuccess.wait(timeout: .now() + 5) == .success, "worker did not resume after success")
withExtendedLifetime(successRequest) {}
withExtendedLifetime((gateRequest, resumeRequest)) {}
let descriptorsContainer = root.appendingPathComponent("descriptors")
let descriptorsFrames = descriptorsContainer.appendingPathComponent("frames")
try FileManager.default.createDirectory(at: descriptorsFrames, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
for _ in 0..<80 {
    let stage = descriptorsFrames.appendingPathComponent(".telegram-sticker-staging-" + UUID().uuidString)
    let op = stage.appendingPathComponent("op-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: op, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try Data("telegram-sticker-staging-v1".utf8).write(to: stage.appendingPathComponent(".owner"))
}
var originalLimit = rlimit()
check(getrlimit(RLIMIT_NOFILE, &originalLimit) == 0, "cannot read descriptor limit")
var constrained = originalLimit
constrained.rlim_cur = min(originalLimit.rlim_cur, 64)
check(setrlimit(RLIMIT_NOFILE, &constrained) == 0, "cannot lower descriptor limit")
let descriptorResult = run(descriptorsContainer, [])
check(setrlimit(RLIMIT_NOFILE, &originalLimit) == 0, "cannot restore descriptor limit")
check(descriptorResult.0, "staging scan exhausted file descriptors")
let directoryLimitContainer = root.appendingPathComponent("directory-limit")
let directoryLimitStage = directoryLimitContainer.appendingPathComponent("frames/.telegram-sticker-staging-" + UUID().uuidString)
try FileManager.default.createDirectory(at: directoryLimitStage, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
for index in 0..<1024 {
    try FileManager.default.createDirectory(at: directoryLimitStage.appendingPathComponent("unknown-\(index)"), withIntermediateDirectories: false)
}
let directoryLimitResult = run(directoryLimitContainer, [])
check(!directoryLimitResult.0 && directoryLimitResult.1.storageLimitReached, "staging directory limit was not enforced")
print("sticker frame export checks passed")
