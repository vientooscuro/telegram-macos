import DocumentXPC
import Foundation
import Postbox
import SwiftSignalKit
import TelegramCore

final class DeletedArchiveRelayMediaQueue {
    struct Batch {
        private(set) var pending: Set<Int32>
        private(set) var succeeded = true

        init(ids: Set<Int32>) {
            pending = ids
        }

        mutating func finish(id: Int32, success: Bool) -> Bool? {
            guard pending.remove(id) != nil else { return nil }
            succeeded = succeeded && success
            return pending.isEmpty ? succeeded : nil
        }
    }

    private struct Job {
        let message: DocumentRelayArchiveMessage
        let descriptor: DocumentRelayArchiveMedia
        let client: DeletedArchiveRelayClient
        let token: String
        let relayPeer: DocumentRelayArchivePeer
        let contentSettings: ContentSettings
        let authorize: () -> Bool
        let isAllowed: () -> Bool
    }

    private struct Active {
        let cancellation: Atomic<Bool>
        let work: MetaDisposable
        var succeeded = false
    }

    private let account: Account
    private let peerId: PeerId
    private var waiting: [Job] = []
    private var known = Set<Int32>()
    private var active: [Int32: Active] = [:]
    private var batch: Batch?
    private var completion: ((Bool) -> Void)?

    init(account: Account, peerId: PeerId) {
        self.account = account
        self.peerId = peerId
    }

    func enqueue(_ page: DocumentRelayArchivePage, client: DeletedArchiveRelayClient, token: String, relayPeer: DocumentRelayArchivePeer,
                 contentSettings: ContentSettings, authorize: @escaping () -> Bool, isAllowed: @escaping () -> Bool,
                 completion: @escaping (Bool) -> Void) {
        precondition(batch == nil)
        for message in page.messages {
            guard !DeletedArchiveHistoryImport.isScheduledTimestamp(message.date),
                  let descriptor = message.media, known.insert(message.messageId).inserted else { continue }
            waiting.append(Job(message: message, descriptor: descriptor, client: client, token: token, relayPeer: relayPeer,
                               contentSettings: contentSettings, authorize: authorize, isAllowed: isAllowed))
        }
        batch = Batch(ids: known)
        self.completion = completion
        if known.isEmpty {
            batch = nil
            self.completion = nil
            DispatchQueue.main.async { completion(true) }
            return
        }
        pump()
    }

    func cancel() {
        batch = nil
        completion = nil
        waiting.removeAll()
        known.removeAll()
        let work = active.values
        active.removeAll()
        for operation in work {
            _ = operation.cancellation.swap(true)
            operation.work.dispose()
        }
    }

    private func pump() {
        while active.count < 2, !waiting.isEmpty {
            let job = waiting.removeFirst()
            let id = job.message.messageId
            guard job.authorize() else {
                known.remove(id)
                finish(id: id, success: false)
                continue
            }
            let cancellation = Atomic(value: false)
            let work = MetaDisposable()
            active[id] = Active(cancellation: cancellation, work: work)
            work.set(run(job, cancellation: cancellation).start(next: { [weak self] success in
                guard self?.active[id]?.work === work else { return }
                self?.active[id]?.succeeded = success
            }, completed: { [weak self] in
                guard let self, self.active[id]?.work === work else { return }
                let succeeded = self.active[id]?.succeeded == true
                self.active.removeValue(forKey: id)
                self.known.remove(id)
                self.finish(id: id, success: succeeded)
                DispatchQueue.main.async { [weak self] in self?.pump() }
            }))
        }
    }

    private func finish(id: Int32, success: Bool) {
        guard let result = batch?.finish(id: id, success: success) else { return }
        batch = nil
        let callback = completion
        completion = nil
        DispatchQueue.main.async { callback?(result) }
    }

    private func run(_ job: Job, cancellation: Atomic<Bool>) -> Signal<Bool, NoError> {
        let account = self.account
        let recordId = account.id
        let accountPeerId = account.peerId
        let peerId = self.peerId
        let id = job.message.messageId
        let descriptor = job.descriptor
        let resource = RemoteDeletedArchiveMedia.resource(for: id, account: account, peerId: peerId, size: descriptor.size, identitySuffix: descriptor.cacheIdentitySuffix)

        let permitted: () -> Bool = {
            !cancellation.with({ $0 }) && job.isAllowed()
        }
        let check: () -> Signal<DeletedArchiveHistoryImport.MediaDisposition, NoError> = {
            DeletedArchiveHistoryImport.mediaDisposition(for: id, resourceId: resource.id, descriptor: descriptor, in: account,
                recordId: recordId, accountPeerId: accountPeerId, peerId: peerId, contentSettings: job.contentSettings,
                isAllowed: permitted) |> deliverOnMainQueue
        }
        let attach: (Media) -> Signal<Bool, NoError> = { media in
            guard permitted(), job.authorize() else { return .single(false) }
            return DeletedArchiveHistoryImport.restoreMedia(job.message, descriptor: descriptor, media: media,
                resourceId: resource.id, into: account, recordId: recordId, accountPeerId: accountPeerId, peerId: peerId,
                contentSettings: job.contentSettings, isAllowed: permitted)
        }
        return (check()
        |> mapToSignal { disposition -> Signal<Bool, NoError> in
            guard permitted(), job.authorize() else { return .single(false) }
            if disposition == .blocked { return .single(false) }
            if disposition == .conflict { return .single(false) }
            if disposition == .skip { return .single(true) }
            return (RemoteDeletedArchiveMedia.isStored(resource, in: account) |> deliverOnMainQueue)
            |> mapToSignal { stored -> Signal<Bool, NoError> in
                guard permitted(), job.authorize() else { return .single(false) }
                if stored, disposition == .refresh { return .single(true) }
                let download = Signal<DocumentRelayArchiveMediaFile?, NoError> { subscriber in
                    let request = job.client.fetchMedia(token: job.token, accountId: accountPeerId.id._internalGetInt64Value(),
                        peer: job.relayPeer, messageId: id, media: descriptor) { result in
                            subscriber.putNext(try? result.get())
                            subscriber.putCompletion()
                        }
                    return ActionDisposable { request.cancel() }
                }
                return download |> mapToSignal { file -> Signal<Bool, NoError> in
                    guard let file, permitted(), job.authorize() else { return .single(false) }
                    return check() |> mapToSignal { current -> Signal<Bool, NoError> in
                        guard permitted(), job.authorize() else { return .single(false) }
                        if current == .blocked { return .single(false) }
                        if current == .conflict { return .single(false) }
                        if current == .skip { return .single(true) }
                        return (RemoteDeletedArchiveMedia.prepare(file: file, descriptor: descriptor, resource: resource, account: account, isAllowed: permitted)
                        |> deliverOnMainQueue)
                        |> mapToSignal { item -> Signal<Bool, NoError> in
                            return item.map(attach) ?? .single(false)
                        }
                    }
                }
            }
        }) |> deliverOnMainQueue
    }

    deinit {
        cancel()
    }
}
