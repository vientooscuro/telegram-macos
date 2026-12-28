import Foundation
import DocumentRecords

public extension DocumentClient {
    @discardableResult
    func parseContact(data: Data, completion: @escaping (DocumentContact?) -> Void) -> DocumentCancellation {
        parseNative(data: data, kind: .contact, as: DocumentContact.self, completion: completion)
    }

    func cachedContact(vCard: String) -> DocumentContact? {
        guard vCard.utf8.prefix(DocumentLimits.maximumContactBytes + 1).count <= DocumentLimits.maximumContactBytes else { return nil }
        return contactCache.value(for: Data(vCard.utf8))
    }

    @discardableResult
    func parseContact(vCard: String, completion: @escaping (DocumentContact?) -> Void) -> DocumentCancellation {
        guard vCard.utf8.prefix(DocumentLimits.maximumContactBytes + 1).count <= DocumentLimits.maximumContactBytes else {
            return deliver(nil, to: completion)
        }
        let data = Data(vCard.utf8)
        if let value = contactCache.value(for: data) { return deliver(value, to: completion) }
        return contactRequests.parse(data, start: { reply in
            if let value = contactCache.value(for: data) { return deliver(value, to: reply) }
            return parseContact(data: data) { [weak self] value in
                self?.contactCache.store(value, for: data)
                reply(value)
            }
        }, rejected: { [callbacks] in callbacks.async(execute: $0) }, completion: completion)
    }

    func prefetchContact(message: String, vCard: String) -> DocumentContactPreview {
        contactPrefetcher.prepare(message: message, vCard: vCard, parse: { [weak self] vCard, reply in
            guard let self else { reply(nil); return DocumentCancellation() }
            return self.parseContact(vCard: vCard, completion: reply)
        }, keepWarm: { [weak self] in self?.keepWarm(prewarm: false) ?? DocumentCancellation() })
    }
}

extension DocumentNativeKind {
    public var maximumBytes: Int {
        switch self {
        case .contact: return DocumentLimits.maximumContactBytes
        case .relayArchive: return DocumentRelayArchiveWire.maximumInputBytes
        case .relayArchivePeers: return DocumentRelayArchivePeersWire.maximumInputBytes
        case .relayArchivePeersError: return DocumentRelayArchivePeersErrorWire.maximumInputBytes
        case .relayArchivePeerRetry, .relayArchivePeerRetryError: return DocumentRelayArchivePeerRetryWire.maximumInputBytes
        case .archivePeersSpool: return DocumentArchivePeersSpoolWire.maximumInputBytes
        case .archivePeersCheckpoint: return DocumentArchivePeersCheckpointWire.maximumInputBytes
        case .relayEditHistory: return DocumentRelayEditHistoryWire.maximumInputBytes
        case .forkReleases: return DocumentForkReleaseWire.maximumInputBytes
        case .googleTranslation, .deeplTranslation, .yandexTranslation: return DocumentTranslationResult.maximumInputBytes
        default: return DocumentLimits.maximumInputBytes
        }
    }

    public var needsImportParser: Bool {
        switch self {
        case .contact, .favicon, .wallpaper, .sizedImage, .preparedSVG, .boundedImage: return false
        default: return true
        }
    }
}

public extension DocumentClient {
    @discardableResult
    func parseNative(data: Data, kind: Int32, validate: @escaping (Data) -> Bool, completion: @escaping (Data?) -> Void) -> DocumentCancellation {
        guard let kind = DocumentNativeKind(rawValue: kind) else { return deliver(nil, to: completion) }
        return parseNative(data: data, kind: kind, decode: { validate($0) ? $0 : nil }, completion: completion)
    }
}
