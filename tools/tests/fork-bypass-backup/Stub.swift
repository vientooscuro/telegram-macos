import Foundation
public enum DocumentNativeKind { case settingsBackup }
public final class DocumentCancellation {}
public final class DocumentClient {
    public init() {}
    public func parseNativeValue<Value>(data: Data, kind: DocumentNativeKind, decode: @escaping (Data) -> Value?, completion: @escaping (Value?) -> Void) -> DocumentCancellation { DocumentCancellation() }
}
public enum DocumentWire {
    public static func decode<T: Decodable>(_ type: T.Type, data: Data) -> T? { try? JSONDecoder().decode(type, from: data) }
}
