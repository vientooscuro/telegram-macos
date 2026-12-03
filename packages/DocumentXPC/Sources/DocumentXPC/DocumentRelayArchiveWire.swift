import Foundation

public struct DocumentRelayArchiveMessage: Equatable {
    public let messageId: Int32
    public let text: String
    public let senderId: Int64?
    public let date: Int32
    public let outgoing: Bool
    public let media: DocumentRelayArchiveMedia?
    public let mediaUnsupported: Bool
    public let metadata: DocumentRelayArchiveMetadata?

    public init(messageId: Int32, text: String, senderId: Int64?, date: Int32, outgoing: Bool, media: DocumentRelayArchiveMedia? = nil, mediaUnsupported: Bool = false, metadata: DocumentRelayArchiveMetadata? = nil) {
        self.messageId = messageId
        self.text = text
        self.senderId = senderId
        self.date = date
        self.outgoing = outgoing
        self.media = media
        self.mediaUnsupported = mediaUnsupported
        self.metadata = metadata
    }
}

public struct DocumentRelayArchiveCursor: Equatable {
    public let token: String
    public let accountId: Int64
    public let peerId: Int64
    public let timestampMicros: Int64
    public let messageId: Int64

    public init(token: String, accountId: Int64, peerId: Int64, timestampMicros: Int64, messageId: Int64) {
        self.token = token
        self.accountId = accountId
        self.peerId = peerId
        self.timestampMicros = timestampMicros
        self.messageId = messageId
    }

    var isValid: Bool {
        !token.isEmpty && token.utf8.count <= 256 && token.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        } && accountId > 0 && peerId != 0 && messageId > 0 &&
        (-62_135_596_800_000_000...253_402_300_799_999_999).contains(timestampMicros)
    }

    func precedes(_ other: DocumentRelayArchiveCursor) -> Bool {
        timestampMicros < other.timestampMicros || (timestampMicros == other.timestampMicros && messageId < other.messageId)
    }
}

public struct DocumentRelayArchivePage: Equatable {
    public let messages: [DocumentRelayArchiveMessage]
    public let hasMore: Bool
    public let nextOffset: Int
    public let paginationVersion: Int?
    public let scannedCount: Int?
    public let nextCursor: DocumentRelayArchiveCursor?

    public init(messages: [DocumentRelayArchiveMessage], hasMore: Bool, nextOffset: Int, paginationVersion: Int? = nil, nextCursor: DocumentRelayArchiveCursor? = nil, scannedCount: Int? = nil) {
        self.messages = messages
        self.hasMore = hasMore
        self.nextOffset = nextOffset
        self.paginationVersion = paginationVersion
        self.scannedCount = scannedCount
        self.nextCursor = nextCursor
    }

    func acceptsCursor(offset: Int, limit: Int, allowShortPages: Bool = false) -> Bool {
        guard (0 ... DocumentRelayArchiveWire.maximumOffset).contains(offset),
              (1 ... DocumentRelayArchiveWire.maximumMessages).contains(limit),
              nextOffset >= offset, nextOffset <= DocumentRelayArchiveWire.maximumOffset else { return false }
        let scanned = nextOffset - offset
        return messages.count <= scanned && scanned <= limit && (hasMore ? (scanned == limit || (allowShortPages && scanned > 0)) : scanned < limit)
    }

    func acceptsCursor(offset: Int, limit: Int, useKeyset: Bool, previous: DocumentRelayArchiveCursor?, accountId: Int64, peerId: Int64?, allowShortPages: Bool = false) -> Bool {
        guard acceptsCursor(offset: offset, limit: limit, allowShortPages: allowShortPages) else { return false }
        if paginationVersion == 1 {
            guard useKeyset, scannedCount == nextOffset - offset else { return false }
            if let cursor = nextCursor {
                return cursor.accountId == accountId && cursor.peerId == peerId && (previous.map { cursor.precedes($0) } ?? true)
            }
            return !hasMore
        }
        return paginationVersion == nil && previous == nil
    }
}

public enum DocumentRelayArchiveWire {
    public static let maximumInputBytes = 4 * 1024 * 1024
    static let maximumReplyBytes = 4 * 1024 * 1024
    public static let maximumMessages = 200
    public static let maximumTextBytes = 16_384
    public static let maximumOffset = Int(Int32.max)
    private static let legacyMagic = Data([68, 79, 67, 65, 82, 67, 72, 1])
    private static let mediaMagic = Data([68, 79, 67, 65, 82, 67, 72, 2])
    private static let keysetMagic = Data([68, 79, 67, 65, 82, 67, 72, 3])
    private static let revisionMagic = Data([68, 79, 67, 65, 82, 67, 72, 4])
    private static let revisionKeysetMagic = Data([68, 79, 67, 65, 82, 67, 72, 5])
    private static let provenanceMagic = Data([68, 79, 67, 65, 82, 67, 72, 6])
    private static let provenanceKeysetMagic = Data([68, 79, 67, 65, 82, 67, 72, 7])
    private static let unsupportedMagic = Data([68, 79, 67, 65, 82, 67, 72, 8])
    private static let unsupportedKeysetMagic = Data([68, 79, 67, 65, 82, 67, 72, 9])
    private static let metadataMagic = Data([68, 79, 67, 65, 82, 67, 72, 10])
    private static let metadataKeysetMagic = Data([68, 79, 67, 65, 82, 67, 72, 11])

    public static func encode(_ page: DocumentRelayArchivePage) -> Data? {
        guard (0 ... maximumOffset).contains(page.nextOffset), page.messages.count <= maximumMessages else { return nil }
        let keyset = page.paginationVersion == 1
        guard page.paginationVersion == nil || keyset,
              keyset ? (page.hasMore == (page.nextCursor != nil) && (page.nextCursor?.isValid ?? true) && (0...maximumMessages).contains(page.scannedCount ?? -1)) : (page.nextCursor == nil && page.scannedCount == nil) else { return nil }
        let hasMetadata = page.messages.contains { $0.metadata != nil }
        let hasUnsupported = hasMetadata || page.messages.contains { $0.mediaUnsupported }
        let hasRevisions = hasUnsupported || page.messages.contains { $0.media?.revision != nil }
        let hasProvenance = hasUnsupported || page.messages.contains { $0.media?.source != nil || $0.media?.generation != nil }
        let containsMedia = keyset || hasUnsupported || page.messages.contains { $0.media != nil }
        let magic = hasMetadata ? (keyset ? metadataKeysetMagic : metadataMagic) : hasUnsupported ? (keyset ? unsupportedKeysetMagic : unsupportedMagic) : hasProvenance ? (keyset ? provenanceKeysetMagic : provenanceMagic) : (hasRevisions ? (keyset ? revisionKeysetMagic : revisionMagic) : (keyset ? keysetMagic : (containsMedia ? mediaMagic : legacyMagic)))
        var writer = DocumentWireWriter(data: magic)
        writer.integer(page.nextOffset)
        writer.integer(page.hasMore ? 1 : 0)
        writer.integer(page.messages.count)
        if keyset {
            writer.integer(page.scannedCount!)
            writer.integer(page.nextCursor == nil ? 0 : 1)
            if let cursor = page.nextCursor {
                writer.string(cursor.token)
                writer.string(String(cursor.accountId))
                writer.string(String(cursor.peerId))
                writer.string(String(cursor.timestampMicros))
                writer.string(String(cursor.messageId))
            }
        }
        var ids = Set<Int32>()
        for message in page.messages {
            guard message.messageId > 0, message.date > 0, message.senderId != 0,
                  message.text.utf8.count <= maximumTextBytes, ids.insert(message.messageId).inserted else { return nil }
            writer.integer(Int(message.messageId))
            writer.integer(Int(message.date))
            let sender = UInt64(bitPattern: message.senderId ?? 0)
            writer.integer(Int(UInt32(truncatingIfNeeded: sender)))
            writer.integer(Int(sender >> 32))
            writer.integer(message.outgoing ? 1 : 0)
            writer.string(message.text)
            if containsMedia {
                if let media = message.media {
                    guard media.isValid, !message.mediaUnsupported else { return nil }
                    writer.integer(1)
                    writer.string(media.kind.rawValue)
                    writer.string(media.mimeType)
                    writer.integer(Int(media.size))
                    writer.integer(Int(media.width ?? 0))
                    writer.integer(Int(media.height ?? 0))
                    writer.number(media.duration ?? -1)
                    writer.string(media.emoji ?? "")
                    if hasRevisions { writer.string(media.revision ?? "") }
                    if hasProvenance {
                        writer.string(media.source ?? "")
                        writer.string(media.generation.map(String.init) ?? "")
                    }
                } else {
                    writer.integer(message.mediaUnsupported ? 2 : 0)
                }
            }
            if hasMetadata {
                guard message.metadata?.isValid(for: message.text) ?? true else { return nil }
                encodeMetadata(message.metadata, into: &writer)
            }
        }
        return writer.data.count <= maximumReplyBytes ? writer.data : nil
    }

    static func decode(_ data: Data) -> DocumentRelayArchivePage? {
        let hasMetadata = data.starts(with: metadataMagic) || data.starts(with: metadataKeysetMagic)
        let hasUnsupported = hasMetadata || data.starts(with: unsupportedMagic) || data.starts(with: unsupportedKeysetMagic)
        let hasProvenance = hasUnsupported || data.starts(with: provenanceMagic) || data.starts(with: provenanceKeysetMagic)
        let hasRevisions = hasProvenance || data.starts(with: revisionMagic) || data.starts(with: revisionKeysetMagic)
        let keyset = data.starts(with: metadataKeysetMagic) || data.starts(with: keysetMagic) || data.starts(with: revisionKeysetMagic) || data.starts(with: provenanceKeysetMagic) || data.starts(with: unsupportedKeysetMagic)
        let containsMedia = hasRevisions || keyset || data.starts(with: mediaMagic)
        guard data.count <= maximumReplyBytes, containsMedia || data.starts(with: legacyMagic) else { return nil }
        return try? data.withUnsafeBytes { bytes in
            var reader = DocumentWireReader(data: data, bytes: bytes)
            let nextOffset = try reader.integer()
            let hasMore = try reader.integer()
            let count = try reader.integer()
            guard nextOffset <= maximumOffset, hasMore <= 1, count <= maximumMessages else { throw DocumentWireError.invalid }
            var cursor: DocumentRelayArchiveCursor?
            var scannedCount: Int?
            if keyset {
                let scanned = try reader.integer()
                guard scanned <= maximumMessages else { throw DocumentWireError.invalid }
                scannedCount = scanned
                let present = try reader.integer()
                guard present <= 1 else { throw DocumentWireError.invalid }
                if present == 1 {
                    let token = try reader.string(limit: 256)
                    guard let account = Int64(try reader.string(limit: 20)), let peer = Int64(try reader.string(limit: 20)),
                          let timestamp = Int64(try reader.string(limit: 20)), let id = Int64(try reader.string(limit: 20)) else { throw DocumentWireError.invalid }
                    let value = DocumentRelayArchiveCursor(token: token, accountId: account, peerId: peer, timestampMicros: timestamp, messageId: id)
                    guard value.isValid else { throw DocumentWireError.invalid }
                    cursor = value
                }
                guard (hasMore == 1) == (cursor != nil) else { throw DocumentWireError.invalid }
            }
            var messages: [DocumentRelayArchiveMessage] = []
            var ids = Set<Int32>()
            for _ in 0..<count {
                guard let messageId = Int32(exactly: try reader.integer()), messageId > 0,
                      let date = Int32(exactly: try reader.integer()), date > 0,
                      ids.insert(messageId).inserted else { throw DocumentWireError.invalid }
                let low = UInt64(try reader.integer())
                let high = UInt64(try reader.integer())
                let sender = Int64(bitPattern: (high << 32) | low)
                let outgoing = try reader.integer()
                guard outgoing <= 1 else { throw DocumentWireError.invalid }
                let text = try reader.string(limit: maximumTextBytes)
                let decoded = containsMedia ? try decodeMedia(&reader, hasRevisions: hasRevisions, hasProvenance: hasProvenance, hasUnsupported: hasUnsupported) : (nil, false)
                let metadata = hasMetadata ? try decodeMetadata(&reader, text: text) : nil
                messages.append(.init(messageId: messageId, text: text, senderId: sender == 0 ? nil : sender, date: date, outgoing: outgoing == 1, media: decoded.0, mediaUnsupported: decoded.1, metadata: metadata))
            }
            guard reader.offset == data.count else { throw DocumentWireError.invalid }
            return DocumentRelayArchivePage(messages: messages, hasMore: hasMore == 1, nextOffset: nextOffset, paginationVersion: keyset ? 1 : nil, nextCursor: cursor, scannedCount: scannedCount)
        }
    }

    private static func encodeMetadata(_ metadata: DocumentRelayArchiveMetadata?, into writer: inout DocumentWireWriter) {
        guard let metadata else { writer.integer(0); return }
        writer.integer(1)
        writer.string(metadata.threadId.map(String.init) ?? "")
        writer.integer(Int(metadata.replyToMessageId ?? 0))
        writer.string(metadata.groupedId.map(String.init) ?? "")
        writer.integer(metadata.incomplete == true ? 1 : 0)
        writer.integer(metadata.entities?.count ?? 0)
        for entity in metadata.entities ?? [] {
            writer.string(entity.type)
            writer.integer(entity.offset)
            writer.integer(entity.length)
            writer.string(entity.url ?? "")
            writer.string(entity.language ?? "")
            writer.string(entity.userId.map(String.init) ?? "")
            writer.string(entity.documentId.map(String.init) ?? "")
            writer.integer(entity.collapsed == nil ? 0 : (entity.collapsed == true ? 2 : 1))
        }
        if let forward = metadata.forward {
            writer.integer(1)
            writer.integer(Int(forward.date))
            encodePeer(forward.sourcePeer, into: &writer)
            encodePeer(forward.authorPeer, into: &writer)
            writer.integer(Int(forward.sourceMessageId ?? 0))
            writer.string(forward.signature ?? "")
        } else {
            writer.integer(0)
        }
    }

    private static func encodePeer(_ peer: DocumentRelayArchiveMetadata.Peer?, into writer: inout DocumentWireWriter) {
        writer.string(peer?.kind ?? "")
        writer.string(peer.map { String($0.id) } ?? "")
    }

    private static func decodePeer(_ reader: inout DocumentWireReader) throws -> DocumentRelayArchiveMetadata.Peer? {
        let kind = try reader.string(limit: 16)
        let id = try reader.string(limit: 20)
        if kind.isEmpty && id.isEmpty { return nil }
        guard let value = Int64(id) else { throw DocumentWireError.invalid }
        return .init(kind: kind, id: value)
    }

    private static func decodeMetadata(_ reader: inout DocumentWireReader, text: String) throws -> DocumentRelayArchiveMetadata? {
        let present = try reader.integer()
        if present == 0 { return nil }
        guard present == 1 else { throw DocumentWireError.invalid }
        let threadString = try reader.string(limit: 20)
        let thread = threadString.isEmpty ? nil : Int64(threadString)
        guard threadString.isEmpty || thread != nil, let reply = Int32(exactly: try reader.integer()) else { throw DocumentWireError.invalid }
        let groupString = try reader.string(limit: 20)
        let group = groupString.isEmpty ? nil : Int64(groupString)
        guard groupString.isEmpty || group != nil else { throw DocumentWireError.invalid }
        let incomplete = try reader.integer()
        guard incomplete <= 1 else { throw DocumentWireError.invalid }
        let count = try reader.integer()
        guard count <= 100 else { throw DocumentWireError.invalid }
        var entities: [DocumentRelayArchiveMetadata.Entity] = []
        for _ in 0..<count {
            let type = try reader.string(limit: 32)
            let offset = try reader.integer()
            let length = try reader.integer()
            let url = try reader.string(limit: 2048)
            let language = try reader.string(limit: 64)
            let user = try reader.string(limit: 20)
            let document = try reader.string(limit: 20)
            let collapsed = try reader.integer()
            guard collapsed <= 2, (user.isEmpty || Int64(user) != nil), (document.isEmpty || Int64(document) != nil) else { throw DocumentWireError.invalid }
            entities.append(.init(type: type, offset: offset, length: length, url: url.isEmpty ? nil : url,
                                  language: language.isEmpty ? nil : language, userId: Int64(user), documentId: Int64(document),
                                  collapsed: collapsed == 0 ? nil : collapsed == 2))
        }
        let presentForward = try reader.integer()
        guard presentForward <= 1 else { throw DocumentWireError.invalid }
        var forward: DocumentRelayArchiveMetadata.Forward?
        if presentForward == 1 {
            guard let date = Int32(exactly: try reader.integer()) else { throw DocumentWireError.invalid }
            let source = try decodePeer(&reader)
            let author = try decodePeer(&reader)
            guard let sourceId = Int32(exactly: try reader.integer()) else { throw DocumentWireError.invalid }
            let signature = try reader.string(limit: 256)
            forward = .init(date: date, sourcePeer: source, authorPeer: author, sourceMessageId: sourceId == 0 ? nil : sourceId, signature: signature.isEmpty ? nil : signature)
        }
        let metadata = DocumentRelayArchiveMetadata(v: 1, threadId: thread, replyToMessageId: reply == 0 ? nil : reply,
                                                    groupedId: group, incomplete: incomplete == 1 ? true : nil, entities: entities.isEmpty ? nil : entities, forward: forward)
        guard metadata.isValid(for: text) else { throw DocumentWireError.invalid }
        return metadata
    }

    private static func decodeMedia(_ reader: inout DocumentWireReader, hasRevisions: Bool, hasProvenance: Bool, hasUnsupported: Bool) throws -> (DocumentRelayArchiveMedia?, Bool) {
        let present = try reader.integer()
        if present == 0 { return (nil, false) }
        if present == 2 && hasUnsupported { return (nil, true) }
        guard present == 1,
              let kind = DocumentRelayArchiveMediaKind(rawValue: try reader.string(limit: 16)) else { throw DocumentWireError.invalid }
        let mime = try reader.string(limit: DocumentRelayArchiveMedia.maximumMIMEBytes)
        let size = Int64(try reader.integer())
        guard let width = Int32(exactly: try reader.integer()), let height = Int32(exactly: try reader.integer()) else {
            throw DocumentWireError.invalid
        }
        let duration = try reader.number()
        let emoji = try reader.string(limit: DocumentRelayArchiveMedia.maximumEmojiBytes)
        let revision = hasRevisions ? try reader.string(limit: 32) : ""
        let source = hasProvenance ? try reader.string(limit: 32) : ""
        let generationString = hasProvenance ? try reader.string(limit: 20) : ""
        let generation = generationString.isEmpty ? nil : Int64(generationString)
        guard generationString.isEmpty || generation != nil else { throw DocumentWireError.invalid }
        let media = DocumentRelayArchiveMedia(kind: kind, mimeType: mime, size: size,
            width: width == 0 ? nil : width, height: height == 0 ? nil : height,
            duration: duration == -1 ? nil : duration, emoji: emoji.isEmpty ? nil : emoji,
            revision: revision.isEmpty ? nil : revision, source: source.isEmpty ? nil : source, generation: generation)
        guard media.isValid else { throw DocumentWireError.invalid }
        return (media, false)
    }
}
