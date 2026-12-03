import Foundation
import DocumentXPC
import InAppSettings
import TelegramCore

enum LocalMessageArchivePageAdapter {
    enum Failure: Error {
        case invalidPage
        case unsupportedRecord
    }

    static func append(_ page: DocumentSavedMessagesFilePage, to stage: LocalMessageRestoreStage, offset: Int64, continuation: DocumentSavedMessagesCursorState) throws -> LocalMessageRestoreStage.Counts {
        guard page.isValid,
              let from = LocalMessageRestoreStage.CursorState(rawValue: continuation.rawValue),
              let next = LocalMessageRestoreStage.CursorState(rawValue: page.continuation.rawValue) else { throw Failure.invalidPage }
        let source = page.identity
        let identity = LocalMessageRestoreStage.SourceIdentity(device: source.device, inode: source.inode, size: source.size, modifiedSeconds: source.modifiedSeconds, modifiedNanoseconds: source.modifiedNanoseconds, changedSeconds: source.changedSeconds, changedNanoseconds: source.changedNanoseconds)
        let records = try page.records.map { record -> MessageSavingRecord in
            guard record.accountPeerId != stage.account || !record.isSyntheticText,
                  let kind = MessageSavingKind(rawValue: record.kind.rawValue) else { throw Failure.unsupportedRecord }
            let mediaKind: MessageSavingMediaKind?
            if let input = record.mediaKind {
                guard let converted = MessageSavingMediaKind(rawValue: input.rawValue) else { throw Failure.unsupportedRecord }
                mediaKind = converted
            } else {
                mediaKind = nil
            }
            return MessageSavingRecord(id: record.id, accountPeerId: record.accountPeerId, peerId: record.peerId, messageId: record.messageId, namespace: record.namespace, date: record.date, authorId: record.authorId, authorName: record.authorName, text: record.text, kind: kind, savedAt: record.savedAt, topicId: record.topicId, mediaPath: record.attachmentName, mediaKind: mediaKind, mediaMimeType: record.mediaMimeType, mediaEmoji: record.mediaEmoji, mediaWidth: record.mediaWidth, mediaHeight: record.mediaHeight, mediaDuration: record.mediaDuration)
        }
        return try stage.append(.init(identity: identity, fromOffset: offset, nextOffset: page.nextOffset, fromState: from, nextState: next, complete: page.complete, records: records))
    }
}

final class LocalMessageArchiveReader {
    enum Failure: Error { case cancelled, accessChanged, invalidArchive }
    typealias Parser = (FileHandle, Int64, DocumentStickerJSONLIdentity?, DocumentSavedMessagesCursorState, @escaping (DocumentSavedMessagesFilePage?) -> Void) -> DocumentCancellation

    private let queue = DispatchQueue(label: "Telegram.LocalMessageArchiveReader", qos: .utility)
    private let stage: LocalMessageRestoreStage
    private let file: FileHandle
    private let parse: Parser
    private let isAllowed: () -> Bool
    private let callbackQueue: DispatchQueue
    private var request: DocumentCancellation?
    private var completion: ((Result<LocalMessageRestoreStage.Counts, Error>) -> Void)?
    private var offset: Int64 = 0
    private var identity: DocumentStickerJSONLIdentity?
    private var continuation: DocumentSavedMessagesCursorState = .start
    private var started = false
    private var finished = false
    private var keepAlive: LocalMessageArchiveReader?

    init(stage: LocalMessageRestoreStage, file: FileHandle, client: DocumentClient = .fast, callbackQueue: DispatchQueue = .main, isAllowed: @escaping () -> Bool) {
        self.stage = stage
        self.file = file
        self.callbackQueue = callbackQueue
        self.isAllowed = isAllowed
        self.parse = { file, offset, identity, continuation, completion in
            client.parseSavedMessagesFile(file: file, offset: offset, expected: identity, continuation: continuation, completion: completion)
        }
    }

    init(stage: LocalMessageRestoreStage, file: FileHandle, callbackQueue: DispatchQueue, isAllowed: @escaping () -> Bool, parse: @escaping Parser) {
        self.stage = stage
        self.file = file
        self.callbackQueue = callbackQueue
        self.isAllowed = isAllowed
        self.parse = parse
    }

    func start(completion: @escaping (Result<LocalMessageRestoreStage.Counts, Error>) -> Void) {
        queue.async {
            guard !self.started else { return }
            self.started = true
            if self.finished {
                self.callbackQueue.async { completion(.failure(Failure.cancelled)) }
                return
            }
            self.completion = completion
            self.keepAlive = self
            do {
                let progress = try self.stage.progress(source: self.file)
                guard let continuation = DocumentSavedMessagesCursorState(rawValue: progress.continuation.rawValue) else { throw Failure.invalidArchive }
                self.offset = progress.offset
                self.continuation = continuation
                if progress.offset > 0 {
                    let source = progress.identity
                    self.identity = DocumentStickerJSONLIdentity(device: source.device, inode: source.inode, size: source.size, modifiedSeconds: source.modifiedSeconds, modifiedNanoseconds: source.modifiedNanoseconds, changedSeconds: source.changedSeconds, changedNanoseconds: source.changedNanoseconds)
                }
                guard self.isAllowed() else { throw Failure.accessChanged }
                if progress.complete { self.finish(.success(progress.counts)) } else { self.readNext() }
            } catch {
                self.finish(.failure(error))
            }
        }
    }

    func cancel() {
        queue.async {
            guard !self.finished else { return }
            self.request?.cancel()
            self.finish(.failure(Failure.cancelled))
        }
    }

    private func readNext() {
        guard isAllowed() else { finish(.failure(Failure.accessChanged)); return }
        let requestedOffset = offset
        let requestedContinuation = continuation
        request = parse(file, requestedOffset, identity, requestedContinuation) { [weak self] page in
            guard let self else { return }
            self.queue.async {
                guard !self.finished else { return }
                self.request = nil
                guard self.isAllowed() else { self.finish(.failure(Failure.accessChanged)); return }
                guard let page else { self.finish(.failure(Failure.invalidArchive)); return }
                do {
                    let counts = try LocalMessageArchivePageAdapter.append(page, to: self.stage, offset: requestedOffset, continuation: requestedContinuation)
                    guard self.isAllowed() else { self.finish(.failure(Failure.accessChanged)); return }
                    self.offset = page.nextOffset
                    self.identity = page.identity
                    self.continuation = page.continuation
                    if page.complete { self.finish(.success(counts)) } else { self.readNext() }
                } catch {
                    self.finish(.failure(error))
                }
            }
        }
    }

    private func finish(_ result: Result<LocalMessageRestoreStage.Counts, Error>) {
        guard !finished else { return }
        finished = true
        request = nil
        let callback = completion
        completion = nil
        keepAlive = nil
        callbackQueue.async { callback?(result) }
    }
}
