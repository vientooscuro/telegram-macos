import Foundation
import TelegramCore
public final class LocalMessageRestoreStage {
    public enum CursorState: Int32 { case start, firstRecordOrEnd, record, afterRecord, trailing }
    public struct SourceIdentity: Equatable {
        public let device: UInt64, inode: UInt64, size: Int64, modifiedSeconds: Int64, modifiedNanoseconds: Int64, changedSeconds: Int64, changedNanoseconds: Int64
        public init(device: UInt64, inode: UInt64, size: Int64, modifiedSeconds: Int64, modifiedNanoseconds: Int64, changedSeconds: Int64, changedNanoseconds: Int64) { self.device = device; self.inode = inode; self.size = size; self.modifiedSeconds = modifiedSeconds; self.modifiedNanoseconds = modifiedNanoseconds; self.changedSeconds = changedSeconds; self.changedNanoseconds = changedNanoseconds }
    }
    public struct Page {
        public let identity: SourceIdentity, fromOffset: Int64, nextOffset: Int64, fromState: CursorState, nextState: CursorState, complete: Bool, records: [MessageSavingRecord], syntheticText: [Bool]
        public init(identity: SourceIdentity, fromOffset: Int64, nextOffset: Int64, fromState: CursorState, nextState: CursorState, complete: Bool, records: [MessageSavingRecord], syntheticText: [Bool]? = nil) { self.syntheticText = syntheticText ?? Array(repeating: false, count: records.count); self.identity = identity; self.fromOffset = fromOffset; self.nextOffset = nextOffset; self.fromState = fromState; self.nextState = nextState; self.complete = complete; self.records = records }
    }
    public struct Counts { public let selected: Int64, otherAccounts: Int64 }
    public struct Progress {
        public let identity: SourceIdentity, offset: Int64, continuation: CursorState, complete: Bool, counts: Counts
    }
    public let account: Int64
    public var page: Page?
    public var resumeOffset: Int64 = 0
    public init(account: Int64) { self.account = account }
    public func progress(source: FileHandle) throws -> Progress {
        Progress(identity: SourceIdentity(device: 1, inode: 2, size: 42, modifiedSeconds: 3, modifiedNanoseconds: 4, changedSeconds: 5, changedNanoseconds: 6), offset: resumeOffset, continuation: resumeOffset == 0 ? .start : .record, complete: false, counts: Counts(selected: 0, otherAccounts: 0))
    }
    public func append(_ page: Page) throws -> Counts { self.page = page; return Counts(selected: Int64(page.records.filter { $0.accountPeerId == account }.count), otherAccounts: Int64(page.records.filter { $0.accountPeerId != account }.count)) }
}
