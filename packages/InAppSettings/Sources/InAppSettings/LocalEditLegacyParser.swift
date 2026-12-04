import Foundation
import ObjectiveC

public enum LocalEditLegacyParser {
    public struct Identity: Equatable {
        public let device: UInt64
        public let inode: UInt64
        public let size: Int64
        public let modifiedSeconds: Int64
        public let modifiedNanoseconds: Int64
        public let changedSeconds: Int64
        public let changedNanoseconds: Int64

        public init(device: UInt64, inode: UInt64, size: Int64, modifiedSeconds: Int64, modifiedNanoseconds: Int64, changedSeconds: Int64, changedNanoseconds: Int64) {
            self.device = device; self.inode = inode; self.size = size
            self.modifiedSeconds = modifiedSeconds; self.modifiedNanoseconds = modifiedNanoseconds
            self.changedSeconds = changedSeconds; self.changedNanoseconds = changedNanoseconds
        }
    }

    public struct Page {
        public let identity: Identity
        public let nextOffset: Int64
        public let continuation: Int32
        public let complete: Bool
        public let records: [Data]

        public init(identity: Identity, nextOffset: Int64, continuation: Int32, complete: Bool, records: [Data]) {
            self.identity = identity; self.nextOffset = nextOffset; self.continuation = continuation
            self.complete = complete; self.records = records
        }
    }

    public typealias Parser = (FileHandle, Int64, Identity?, Int32, @escaping (Page?) -> Void) -> (() -> Void)
    private static let lock = NSObject()
    private static var parser: Parser?

    public static func install(_ parser: @escaping Parser) {
        objc_sync_enter(lock)
        self.parser = parser
        objc_sync_exit(lock)
    }

    static func parse(file: FileHandle, offset: Int64, identity: Identity?, continuation: Int32, completion: @escaping (Page?) -> Void) -> (() -> Void)? {
        objc_sync_enter(lock)
        let parser = self.parser
        objc_sync_exit(lock)
        return parser?(file, offset, identity, continuation, completion)
    }
}
