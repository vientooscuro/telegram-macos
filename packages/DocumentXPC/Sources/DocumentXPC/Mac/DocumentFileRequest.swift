import DocumentRecords
import Foundation
import IsolatedBulk
import PlatformServices

public enum DocumentFileRequest: Codable {
    case stickerPage(Int, Data)
    case stickerImport(Bool)
    case stickerJSONL(Int64, DocumentStickerJSONLIdentity?)
    case savedMessages(Int64, DocumentStickerJSONLIdentity?, DocumentSavedMessagesCursorState, Bool)

    private static let single = IsolatedOperationID(rawValue: 101)
    private static let multiple = IsolatedOperationID(rawValue: 102)

    public static func handles(_ id: IsolatedOperationID) -> Bool { id == single || id == multiple }

    var operation: IsolatedOperationID {
        if case .stickerImport = self { return Self.multiple }
        return Self.single
    }

    var cost: Int {
        switch self {
        case let .stickerPage(length, _): return length
        case .stickerImport: return DocumentStickerPageLimits.maximumBytes
        case .stickerJSONL: return DocumentStickerJSONLLimits.maximumScanBytes
        case .savedMessages: return DocumentSavedMessagesFileLimits.maximumScanBytes
        }
    }

    private var valid: Bool {
        switch self {
        case let .stickerPage(length, digest):
            return (5...DocumentStickerPageLimits.maximumBytes).contains(length) && digest.count == 32
        case .stickerImport:
            return true
        case let .stickerJSONL(offset, expected):
            return offset >= 0 && offset <= Int64(DocumentStickerJSONLLimits.maximumFileBytes) && (expected.map { $0.size >= offset } ?? true)
        case let .savedMessages(offset, expected, state, _):
            guard offset >= 0, offset < DocumentSavedMessagesFileLimits.maximumFileBytes else { return false }
            if offset == 0 { return expected == nil && state == .start }
            return expected.map { $0.size > offset && $0.size <= DocumentSavedMessagesFileLimits.maximumFileBytes } ?? false
        }
    }

    public static func decode(_ request: IsolatedMessage, as id: IsolatedOperationID) -> Self? {
        guard handles(id), request.attachments.surfaces.isEmpty, request.attachments.files.count == (id == multiple ? 3 : 1),
              request.data.count <= 2048, let value = DocumentWire.decode(Self.self, data: request.data),
              value.operation == id, value.valid else { return nil }
        return value
    }

    static let operations = [single, multiple].map { id in
        IsolatedOperation(id: id, maximumRequestBytes: 2048, maximumReplyBytes: IsolatedMessage.maximumInlineBytes,
                          timeLimit: DocumentLimits.watchdog, requestAttachments: IsolatedAttachmentCount(files: id == multiple ? 3 : 1),
                          replyAttachments: DocumentLimits.replyAttachments, lane: 1,
                          validateRequest: { decode($0, as: id) != nil },
                          validateReply: { reply, _ in reply.bulkCount.map { (1...DocumentLimits.maximumReplyBytes).contains($0) } == true })
    }

    func submit<Value>(_ files: [FileHandle], client: DocumentClient, decode: @escaping (Data) -> Value?, completion: @escaping (Value?) -> Void) -> DocumentCancellation {
        guard valid, let metadata = DocumentWire.encode(self) else { return client.deliver(nil, to: completion) }
        var owned: [FileHandle] = []
        var identity = metadata
        for file in files {
            let fd = dup(file.fileDescriptor)
            guard fd >= 0 else { return client.deliver(nil, to: completion) }
            owned.append(FileHandle(fileDescriptor: fd, closeOnDealloc: true))
            var info = stat()
            guard fstat(fd, &info) == 0 else { return client.deliver(nil, to: completion) }
            if owned.count <= 2 {
                identity.append(contentsOf: ":\(info.st_dev):\(info.st_ino):\(info.st_size):\(info.st_mtimespec.tv_sec):\(info.st_mtimespec.tv_nsec)".utf8)
            }
        }
        let message = IsolatedMessage(metadata, attachments: IsolatedAttachments(files: owned))
        return client.submitFile(operation, message: message, cost: cost, digest: DocumentDigest.bytes(identity, prefix: "file"), decode: decode, completion: completion)
    }
}

public extension DocumentClient {
    @discardableResult
    func parseStickerPage(file: FileHandle, length: Int, digest: Data, completion: @escaping (DocumentStickerIndex?) -> Void) -> DocumentCancellation {
        DocumentFileRequest.stickerPage(length, digest).submit([file], client: self, decode: { bytes in
            guard let index = DocumentWire.decode(DocumentStickerIndex.self, data: bytes), index.isValid else { return nil }
            return index
        }, completion: completion)
    }

    @discardableResult
    func parseStickerImport(metadata: FileHandle, vectors: FileHandle?, completion: @escaping (DocumentStickerImportOutput?) -> Void) -> DocumentCancellation {
        var template = Array(FileManager.default.temporaryDirectory.appendingPathComponent("telegram-sticker-output-XXXXXX").path.utf8CString)
        let descriptor = mkstemp(&template)
        guard descriptor >= 0 else { return deliver(nil, to: completion) }
        let output = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        guard unlink(&template) == 0, fchmod(descriptor, S_IRUSR | S_IWUSR) == 0 else { return deliver(nil, to: completion) }
        return DocumentFileRequest.stickerImport(vectors == nil).submit([metadata, vectors ?? metadata, output], client: self, decode: { bytes in
            DocumentWire.decode(DocumentStickerPageManifest.self, data: bytes).flatMap { DocumentStickerImportOutput(file: output, manifest: $0) }
        }, completion: completion)
    }

    @discardableResult
    func parseStickerJSONL(file: FileHandle, offset: Int64, expected: DocumentStickerJSONLIdentity?, completion: @escaping (DocumentStickerJSONLBatch?) -> Void) -> DocumentCancellation {
        DocumentFileRequest.stickerJSONL(offset, expected).submit([file], client: self, decode: { reply in
            guard reply.count <= DocumentStickerJSONLLimits.maximumReplyBytes,
                  let batch = DocumentWire.decode(DocumentStickerJSONLBatch.self, data: reply), batch.isValid,
                  expected == nil || batch.identity == expected,
                  batch.nextOffset >= offset, batch.nextOffset - offset <= Int64(DocumentStickerJSONLLimits.maximumScanBytes),
                  batch.complete || batch.nextOffset > offset else { return nil }
            return batch
        }, completion: completion)
    }

    @discardableResult
    func parseSavedMessagesFile(file: FileHandle, offset: Int64, expected: DocumentStickerJSONLIdentity?, continuation: DocumentSavedMessagesCursorState = .start, legacy: Bool = false, completion: @escaping (DocumentSavedMessagesFilePage?) -> Void) -> DocumentCancellation {
        DocumentFileRequest.savedMessages(offset, expected, continuation, legacy).submit([file], client: self, decode: { reply in
            guard reply.count <= DocumentSavedMessagesFileLimits.maximumReplyBytes,
                  let page = DocumentWire.decode(DocumentSavedMessagesFilePage.self, data: reply), page.isValid(legacy: legacy),
                  expected == nil || page.identity == expected,
                  continuation != .trailing || (page.continuation == .trailing && page.records.isEmpty),
                  page.nextOffset >= offset, page.nextOffset - offset <= Int64(DocumentSavedMessagesFileLimits.maximumScanBytes),
                  page.complete || page.nextOffset > offset else { return nil }
            return page
        }, completion: completion)
    }
}
