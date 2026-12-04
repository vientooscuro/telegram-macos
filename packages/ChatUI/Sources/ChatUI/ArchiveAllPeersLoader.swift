import DocumentXPC
import Foundation

final class ArchiveAllPeersLoadCancellation {
    private let queue = DispatchQueue(label: "ArchiveAllPeersLoadCancellation")
    private var cancelled = false
    private var operation: DocumentCancellation?
    var isCancelled: Bool { queue.sync { cancelled } }
    func cancel() {
        let operation = queue.sync { () -> DocumentCancellation? in
            cancelled = true
            let value = self.operation
            self.operation = nil
            return value
        }
        operation?.cancel()
    }
    func install(_ operation: DocumentCancellation) {
        let cancel = queue.sync { () -> Bool in
            if cancelled { return true }
            self.operation = operation
            return false
        }
        if cancel { operation.cancel() }
    }
}

enum ArchiveAllPeersLoader {
    typealias Parser = (Data, @escaping (DocumentArchivePeersCheckpoint?) -> Void) -> DocumentCancellation

    static func load(scope: ArchiveAllPeersScope, storage: ArchiveAllPeersStorage, documentClient: DocumentClient = .fast,
                     completion: @escaping (Result<ArchiveAllPeersQueue, Error>) -> Void) -> ArchiveAllPeersLoadCancellation {
        load(scope: scope, storage: storage, parse: { data, completion in
            documentClient.parseArchivePeersCheckpoint(data: data, completion: completion)
        }, completion: completion)
    }

    static func load(scope: ArchiveAllPeersScope, storage: ArchiveAllPeersStorage, parse: @escaping Parser,
                     completion: @escaping (Result<ArchiveAllPeersQueue, Error>) -> Void) -> ArchiveAllPeersLoadCancellation {
        let cancellation = ArchiveAllPeersLoadCancellation()
        DispatchQueue.global(qos: .utility).async {
            do {
                let bytes = try storage.load()
                guard !cancellation.isCancelled else { return }
                guard let bytes else {
                    completion(Result { try ArchiveAllPeersQueue(scope: scope, storage: storage, saved: nil, bytes: nil) })
                    return
                }
                let operation = parse(bytes) { value in
                    guard !cancellation.isCancelled else { return }
                    do {
                        guard let value else { throw ArchiveAllPeersError.invalidCheckpoint }
                        let loadedScope = ArchiveAllPeersScope(profile: value.scope.profile, accountRecord: value.scope.accountRecord, user: value.scope.user, sourceIdentity: value.scope.sourceIdentity)
                        let saved = ArchiveAllPeersCheckpoint(scope: loadedScope, cursor: value.cursor, generation: value.generation, scanning: value.scanning,
                                                              pending: value.pending, retained: value.retained, confirmed: value.confirmed)
                        guard try storage.load() == bytes else { throw ArchiveAllPeersStorageError.conflict }
                        let queue = try ArchiveAllPeersQueue(scope: scope, storage: storage, saved: saved, bytes: bytes)
                        guard !cancellation.isCancelled else { return }
                        completion(.success(queue))
                    } catch {
                        if !cancellation.isCancelled { completion(.failure(error)) }
                    }
                }
                cancellation.install(operation)
            } catch {
                if !cancellation.isCancelled { completion(.failure(error)) }
            }
        }
        return cancellation
    }
}
