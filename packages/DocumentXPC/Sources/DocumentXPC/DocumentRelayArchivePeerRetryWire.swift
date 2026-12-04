import Foundation

public enum DocumentRelayArchivePeerRetryResult: Equatable {
    case available(Int64)
    case denied
}

public enum DocumentRelayArchivePeerRetryWire {
    public static let maximumInputBytes = 1024
    private static let magic = Data([68, 79, 67, 82, 69, 84, 82, 1])
    private static let retainRestart = Data([68, 79, 67, 82, 69, 82, 82, 1])

    public static func encode(_ value: DocumentRelayArchivePeerRetryResult) -> Data? {
        var writer = DocumentWireWriter(data: magic)
        switch value {
        case let .available(peer):
            guard peer != 0, peer != Int64.min else { return nil }
            let bits = UInt64(bitPattern: peer)
            writer.integer(1)
            writer.integer(Int(UInt32(truncatingIfNeeded: bits)))
            writer.integer(Int(bits >> 32))
        case .denied:
            writer.integer(0)
        }
        return writer.data
    }

    static func decode(_ data: Data) -> DocumentRelayArchivePeerRetryResult? {
        guard data.count <= 20, data.starts(with: magic) else { return nil }
        return try? data.withUnsafeBytes { bytes in
            var reader = DocumentWireReader(data: data, bytes: bytes)
            let flag = try reader.integer()
            let result: DocumentRelayArchivePeerRetryResult
            if flag == 0 {
                result = .denied
            } else if flag == 1 {
                let low = UInt64(try reader.integer())
                let high = UInt64(try reader.integer())
                let peer = Int64(bitPattern: (high << 32) | low)
                guard peer != 0, peer != Int64.min else { throw DocumentWireError.invalid }
                result = .available(peer)
            } else {
                throw DocumentWireError.invalid
            }
            guard reader.offset == data.count else { throw DocumentWireError.invalid }
            return result
        }
    }

    public static func retainRestartReply() -> Data { retainRestart }
    static func isRetainRestart(_ data: Data) -> Bool { data == retainRestart }
}
