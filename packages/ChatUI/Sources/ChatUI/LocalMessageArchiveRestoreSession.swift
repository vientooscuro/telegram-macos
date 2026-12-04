import Cocoa
import CoreGraphics
import Darwin
import DocumentXPC
import Foundation
import HiddenChats
import InAppSettings
import LoomCore
import Postbox
import SwiftSignalKit
import TelegramContext
import TelegramCore
import TelegramTheme

final class LocalMessageArchiveRestoreSession {
    let state = ValuePromise<Value>(.record(["status": .string(""), "busy": .bool(false), "preview": .bool(false), "attachments": .bool(false), "needsFolder": .bool(false), "count": .int(0), "other": .int(0), "missing": .int(0)]), ignoreRepeated: true)
    private let context: any AccountContextProtocol
    private let allowed: (PeerId?) -> Bool
    private let peerWatch = MetaDisposable()
    private var gate: LocalMessageRestoreAccessGate?
    private var stage: LocalMessageRestoreStage?
    private var reader: LocalMessageArchiveReader?
    private var sourceDirectory: URL?
    private var sourceIsDirectory = false
    private var attachmentsFolder: URL?
    private var attachmentsScope = false
    private var hasAttachments = false
    private var sourceScope = false
    private var visibility: HiddenChatsVisibility?
    private var epoch: UInt64 = 0
    private var busy = false
    private var preview = false
    private var selected: Int64 = 0
    private var other: Int64 = 0
    private var missing = 0

    init(context: any AccountContextProtocol, allowed: @escaping (PeerId?) -> Bool) {
        self.context = context
        self.allowed = allowed
    }

    func choose() {
        guard !busy, allowed(nil) else { return }
        discard()
        missing = 0
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        busy = true
        publish("")
        let panelEpoch = epoch
        panel.beginSheetModal(for: context.window) { [weak self] response in
            guard let self, self.epoch == panelEpoch else { return }
            guard response == .OK, let directory = panel.url, self.allowed(nil) else { self.finish(""); return }
            guard let gate = LocalMessageRestoreAccessGate.acquire(ifAllowed: { self.allowed(nil) }, validate: Self.sessionIsUnlocked) else { self.finish("changed"); return }
            self.gate = gate
            self.epoch &+= 1
            let epoch = self.epoch
            self.busy = true
            self.publish("reading")
            let scoped = directory.startAccessingSecurityScopedResource()
            self.sourceDirectory = directory
            self.sourceScope = scoped
            let isDirectory = (try? directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            self.sourceIsDirectory = isDirectory
            let records = isDirectory ? directory.appendingPathComponent("records.json") : directory
            let account = self.context.peerId.toInt64()
            guard let root = LocalDeletedMessagesJournal.shared.restoreStagingRoot else { self.finishFailure("failed"); return }
            DispatchQueue.global(qos: .utility).async { [weak self] in
                do {
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                    let descriptor = open(records.path, O_RDONLY | O_NOFOLLOW)
                    guard descriptor >= 0 else { throw LocalMessageArchiveReader.Failure.invalidArchive }
                    let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
                    let stage = try LocalMessageRestoreStage(directory: root, account: account, source: file)
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.epoch == epoch, self.gate === gate, gate.isValid, self.allowed(nil) else {
                            Self.discard(stage)
                            return
                        }
                        self.stage = stage
                        let reader = LocalMessageArchiveReader(stage: stage, file: file, isAllowed: { gate.isValid })
                        self.reader = reader
                        reader.start { [weak self] result in
                            guard let self, self.epoch == epoch, self.gate === gate else { Self.discard(stage); return }
                            self.reader = nil
                            switch result {
                            case let .success(counts):
                                self.selected = counts.selected
                                self.other = counts.otherAccounts
                                self.checkPeers(stage, gate: gate, epoch: epoch) { [weak self] visibility, hasAttachments in
                                    self?.ready(visibility, hasAttachments: hasAttachments)
                                }
                            case .failure:
                                self.finishFailure(gate.isValid ? "failed" : "changed")
                            }
                        }
                    }
                } catch {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.epoch == epoch else { return }
                        self.finishFailure("failed")
                    }
                }
            }
        }
    }

    private func checkPeers(_ stage: LocalMessageRestoreStage, gate: LocalMessageRestoreAccessGate, epoch: UInt64, after: Int64? = nil, complete: @escaping (HiddenChatsVisibility, Bool) -> Void) {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            do {
                let ids = try stage.selectedPeers(after: after).map { PeerId($0) }
                let hasAttachments = ids.isEmpty ? try stage.containsAttachments() : false
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.epoch == epoch else { return }
                    guard gate.isValid, self.allowed(nil), ids.allSatisfy({ self.allowed($0) }) else { self.finishFailure("changed"); return }
                    if ids.isEmpty {
                        guard let visibility = HiddenChatsContext.context(for: self.context.account).currentIfLoaded else { self.finishFailure("changed"); return }
                        complete(visibility, hasAttachments)
                        return
                    }
                    let keys = ids.map { PostboxViewKey.peer(peerId: $0, components: [.cachedData]) }
                    self.peerWatch.set((self.context.account.postbox.combinedView(keys: keys) |> take(1) |> deliverOnMainQueue).start(next: { [weak self] views in
                        guard let self, self.epoch == epoch else { return }
                        let permitted = ids.allSatisfy { id in
                            let key = PostboxViewKey.peer(peerId: id, components: [.cachedData])
                            let peer = (views.views[key] as? PeerView)?.peers[id]
                            return peer?.restrictionText(self.context.contentSettings) == nil && self.allowed(id)
                        }
                        guard permitted, gate.isValid else { self.finishFailure("changed"); return }
                        self.checkPeers(stage, gate: gate, epoch: epoch, after: ids.last?.toInt64(), complete: complete)
                    }))
                }
            } catch {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.epoch == epoch else { return }
                    self.finishFailure("failed")
                }
            }
        }
    }

    private func ready(_ visibility: HiddenChatsVisibility, hasAttachments: Bool) {
        self.visibility = visibility
        self.hasAttachments = hasAttachments
        busy = false
        preview = true
        publish("preview")
    }

    func chooseAttachments() {
        guard preview, !busy, !sourceIsDirectory, let sourceDirectory, gate?.isValid == true else { return }
        let parent = sourceDirectory.deletingLastPathComponent().standardizedFileURL
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = parent
        let request = epoch
        panel.beginSheetModal(for: context.window) { [weak self] response in
            guard let self, self.epoch == request, response == .OK, let folder = panel.url, LocalMessageArchivePaths.siblingAttachments(file: sourceDirectory, authorizedFolder: folder) != nil,
                  self.gate?.isValid == true, self.allowed(nil) else { return }
            if self.attachmentsScope { self.attachmentsFolder?.stopAccessingSecurityScopedResource() }
            self.attachmentsFolder = folder
            self.attachmentsScope = folder.startAccessingSecurityScopedResource()
            self.publish("preview")
        }
    }

    func apply(recordsOnly: Bool) {
        guard !busy, preview, let stage, let gate, gate.isValid, let sourceDirectory, let visibility, allowed(nil) else { return }
        if !recordsOnly && hasAttachments && !sourceIsDirectory && attachmentsFolder == nil { publish("folderRequired"); return }
        busy = true
        preview = false
        publish("applying")
        let account = context.peerId.toInt64()
        let target = MessageSavingBridge.savedAttachmentsDirectory
        let parent = sourceIsDirectory ? sourceDirectory : attachmentsFolder
        let attachments = sourceIsDirectory ? parent?.appendingPathComponent("Saved Attachments", isDirectory: true) : parent.flatMap { LocalMessageArchivePaths.siblingAttachments(file: sourceDirectory, authorizedFolder: $0) }
        let epoch = self.epoch
        DispatchQueue.global(qos: .utility).async { [weak self] in
            do {
                let checkpoint = try LocalDeletedMessagesJournal.shared.restoreCheckpoint(account: account, edits: .shared)
                let mode: LocalDeletedMessagesJournal.RestoreMode = .merge
                let allowed: () -> Bool = { gate.isValid }
                let peerAllowed: (Int64) -> Bool = { gate.isValid && visibility.isVisible(PeerId($0)) }
                if recordsOnly { try stage.prepareRecordsOnly(isAllowed: allowed) }
                else { try stage.inspectAttachments(from: attachments, to: target, isAllowed: allowed) }
                try LocalDeletedMessagesJournal.shared.preflightRestore(stage: stage, checkpoint: checkpoint, mode: mode, gate: gate, isPeerAllowed: peerAllowed, isAllowed: allowed)
                if !recordsOnly { _ = try stage.prepareAttachments(from: attachments, to: target, isAllowed: allowed) }
                let missing: Int
                if recordsOnly { missing = 0 } else { missing = try stage.missingAttachmentCount() }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.epoch == epoch else { Self.discard(stage); return }
                    self.missing = missing
                    self.checkPeers(stage, gate: gate, epoch: epoch) { [weak self] refreshed, _ in
                        self?.commit(stage, checkpoint: checkpoint, gate: gate, visibility: refreshed, target: target, epoch: epoch, recordsOnly: recordsOnly)
                    }
                }
            } catch {
                Self.discard(stage)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.epoch == epoch else { return }
                    self.stage = nil
                    self.finish(gate.isValid ? "failed" : "changed")
                }
            }
        }
    }

    private func commit(_ stage: LocalMessageRestoreStage, checkpoint: LocalDeletedMessagesJournal.RestoreCheckpoint, gate: LocalMessageRestoreAccessGate, visibility: HiddenChatsVisibility, target: URL, epoch: UInt64, recordsOnly: Bool) {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            do {
                let result = try LocalDeletedMessagesJournal.shared.applyRestore(stage: stage, checkpoint: checkpoint, mode: .merge, edits: .shared, targetDirectory: target, gate: gate, isPeerAllowed: { gate.isValid && visibility.isVisible(PeerId($0)) }, isAllowed: { gate.isValid })
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.epoch == epoch else { return }
                    self.stage = nil
                    self.finish(result == .appliedCleanupPending || result == .alreadyAppliedCleanupPending ? "cleanup" : (recordsOnly ? "doneRecordsOnly" : "done"))
                }
            } catch {
                Self.discard(stage)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.epoch == epoch else { return }
                    self.stage = nil
                    self.finish(gate.isValid ? "failed" : "changed")
                }
            }
        }
    }

    func discard() {
        epoch &+= 1
        gate?.invalidate()
        gate = nil
        reader?.cancel()
        reader = nil
        peerWatch.set(nil)
        if let stage { Self.discard(stage) }
        stage = nil
        finish("")
    }

    private func finishFailure(_ status: String) {
        gate?.invalidate()
        reader?.cancel()
        reader = nil
        peerWatch.set(nil)
        if let stage { Self.discard(stage) }
        stage = nil
        finish(status)
    }

    private func finish(_ status: String) {
        peerWatch.set(nil)
        if sourceScope { sourceDirectory?.stopAccessingSecurityScopedResource() }
        if attachmentsScope { attachmentsFolder?.stopAccessingSecurityScopedResource() }
        sourceScope = false
        attachmentsScope = false
        attachmentsFolder = nil
        sourceDirectory = nil
        sourceIsDirectory = false
        hasAttachments = false
        gate = nil
        visibility = nil
        busy = false
        preview = false
        publish(status)
    }

    private func publish(_ status: String) {
        state.set(.record(["status": .string(status), "busy": .bool(busy), "preview": .bool(preview), "attachments": .bool(hasAttachments), "needsFolder": .bool(hasAttachments && !sourceIsDirectory && attachmentsFolder == nil), "count": .int(Int(selected)), "other": .int(Int(other)), "missing": .int(missing)]))
    }

    private static func discard(_ stage: LocalMessageRestoreStage) {
        DispatchQueue.global(qos: .utility).async {
            _ = try? stage.discard(targetDirectory: MessageSavingBridge.savedAttachmentsDirectory, deleted: .shared)
        }
    }

    private static func sessionIsUnlocked() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (session["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue != true
    }

    deinit {
        gate?.invalidate()
        reader?.cancel()
        peerWatch.dispose()
        if let stage { Self.discard(stage) }
        if sourceScope { sourceDirectory?.stopAccessingSecurityScopedResource() }
        if attachmentsScope { attachmentsFolder?.stopAccessingSecurityScopedResource() }
    }
}
