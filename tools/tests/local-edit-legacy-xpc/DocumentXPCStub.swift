import Foundation
public struct DocumentStickerJSONLIdentity: Codable, Equatable {
    public let device: UInt64, inode: UInt64, size: Int64, modifiedSeconds: Int64, modifiedNanoseconds: Int64, changedSeconds: Int64, changedNanoseconds: Int64
    public init(device: UInt64, inode: UInt64, size: Int64, modifiedSeconds: Int64, modifiedNanoseconds: Int64, changedSeconds: Int64, changedNanoseconds: Int64) { self.device = device; self.inode = inode; self.size = size; self.modifiedSeconds = modifiedSeconds; self.modifiedNanoseconds = modifiedNanoseconds; self.changedSeconds = changedSeconds; self.changedNanoseconds = changedNanoseconds }
}
public final class DocumentCancellation { public init() {} }
public enum DocumentNativeKind { case savedMessagesBackup }
public enum DocumentWire { public static func decode<T: Decodable>(_ type: T.Type, data: Data) -> T? { try? JSONDecoder().decode(type, from: data) } }
public final class DocumentClient {
    public func parseNativeValue<T>(data: Data, kind: DocumentNativeKind, decode: @escaping (Data) -> T?, completion: @escaping (T?) -> Void) -> DocumentCancellation { DocumentCancellation() }
}
