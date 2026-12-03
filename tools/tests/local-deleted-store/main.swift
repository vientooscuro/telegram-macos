import Foundation
import SQLite3
import TelegramCore

let scopedChange = LocalDeletedMessagesChange(revision: 1, peers: [LocalDeletedMessagesPeer(account: 11, peer: 22)])
precondition(scopedChange.affects(account: 11, peer: 22))
precondition(!scopedChange.affects(account: 11, peer: 23))
precondition(!scopedChange.affects(account: 12, peer: 22))
precondition(LocalDeletedMessagesChange(revision: 2, peers: nil).affects(account: 12, peer: 23))

enum TestFailure: Error { case failed }
func check(_ condition: @autoclosure () throws -> Bool) throws {
    guard try condition() else { throw TestFailure.failed }
}
func catalog(_ store: LocalDeletedMessagesDatabase, account: Int64, search: String) throws -> [LocalDeletedMessagesJournal.CatalogEntry] {
    var cursor: Int64?
    var through: Int64?
    var accumulator = LocalDeletedMessagesJournal.CatalogAccumulator(search: search)
    repeat {
        let page = try store.catalogPage(account: account, after: cursor ?? 0, through: through, limit: 1)
        accumulator.append(page.records)
        through = page.through
        cursor = page.nextCursor
    } while cursor != nil
    return accumulator.result
}
let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
let scopedDirectory = directory.appendingPathComponent("scoped")
try FileManager.default.createDirectory(at: scopedDirectory, withIntermediateDirectories: true)
let scopedJournal = LocalDeletedMessagesJournal()
scopedJournal.start(in: scopedDirectory)
try check(scopedJournal.flush())
var scopedA: [Int] = []
var scopedB: [Int] = []
let scopedASubscription = scopedJournal.changes(account: 1, peer: 3).start { scopedA.append($0) }
let scopedBSubscription = scopedJournal.changes(account: 2, peer: 3).start { scopedB.append($0) }
scopedJournal.append(.init(id: "scoped-a", accountPeerId: 1, peerId: 3, messageId: 1, date: 1, text: "a"))
try check(scopedJournal.flush())
try check(scopedA.count == 2 && scopedB.count == 1)
scopedJournal.append(.init(id: "scoped-b", accountPeerId: 2, peerId: 3, messageId: 2, date: 2, text: "b"))
try check(scopedJournal.flush())
try check(scopedA.count == 2 && scopedB.count == 2)
scopedJournal.updateMediaPath(account: 1, peer: 3, namespace: 0, message: 1, path: "path")
try check(scopedJournal.flush())
try check(scopedA.count == 3 && scopedB.count == 2)
scopedASubscription.dispose()
scopedBSubscription.dispose()
for index in 0..<130 {
    scopedJournal.append(.init(id: "page-\(index)", accountPeerId: 1, peerId: 7, messageId: Int32(index), date: Int32(index), text: "entry"))
}
try check(scopedJournal.flush())
guard case let .success(scopedFirstPage) = scopedJournal.catalogPage(account: 1, after: nil, through: nil), let nextCursor = scopedFirstPage.nextCursor else { throw TestFailure.failed }
try check(scopedFirstPage.records.count <= 128)
scopedJournal.append(.init(id: "interleaved", accountPeerId: 1, peerId: 7, messageId: 500, date: 500, text: "new"))
try check(scopedJournal.flush())
guard case let .success(scopedNextPage) = scopedJournal.catalogPage(account: 1, after: nextCursor, through: scopedFirstPage.through) else { throw TestFailure.failed }
try check(!scopedNextPage.records.contains(where: { $0.id == "interleaved" }))
var requestedPages = 0
let cancelledResult = LocalDeletedMessagesJournal.scanCatalog(search: "entry", fetch: { cursor, through in
    requestedPages += 1
    return scopedJournal.catalogPage(account: 1, after: cursor, through: through)
}, isCancelled: { requestedPages >= 2 })
if case .some = cancelledResult { throw TestFailure.failed }
try check(requestedPages == 2)
defer { try? FileManager.default.removeItem(at: directory) }
let catalogDirectory = directory.appendingPathComponent("catalog-versions")
try FileManager.default.createDirectory(at: catalogDirectory, withIntermediateDirectories: true)
do {
    let store = try LocalDeletedMessagesDatabase(directory: catalogDirectory)
    for index in 0..<260 {
        _ = try store.append(.init(id: "version-\(index)", accountPeerId: 1, peerId: 6, messageId: 1, date: 10, text: "version \(index)", savedAt: Int32(index)))
    }
    _ = try store.append(.init(id: "other-account", accountPeerId: 2, peerId: 6, messageId: 2, date: 11, text: "private"))
    let start = try store.catalogPage(account: 1, after: 0, through: nil, limit: 128)
    try check(start.records.isEmpty && start.nextCursor != nil)
    _ = try store.append(.init(id: "newer", accountPeerId: 1, peerId: 6, messageId: 1, date: 10, text: "newer", savedAt: 1000))
    var records = start.records
    var cursor = start.nextCursor
    while let next = cursor {
        let page = try store.catalogPage(account: 1, after: next, through: start.through, limit: 128)
        records += page.records
        cursor = page.nextCursor
    }
    try check(records.count == 1 && records[0].text == "version 259")
    var prior = LocalDeletedMessagesJournal.CatalogAccumulator(search: "version 100")
    prior.append(records)
    try check(prior.result.first?.matchesSearch == false && prior.result.first?.count == 1)
    var latest = LocalDeletedMessagesJournal.CatalogAccumulator(search: "version 259")
    latest.append(records)
    try check(latest.result.first?.matchesSearch == true)
    try check(try catalog(store, account: 2, search: "private").first?.matchesSearch == true)
}
let displayDirectory = directory.appendingPathComponent("display-order")
try FileManager.default.createDirectory(at: displayDirectory, withIntermediateDirectories: true)
do {
    let store = try LocalDeletedMessagesDatabase(directory: displayDirectory)
    for index in 0..<260 {
        _ = try store.append(.init(id: "order-\(index)", accountPeerId: 7, peerId: 11, messageId: Int32(index / 2), namespace: Int32(index % 2), date: Int32(index / 7), text: "entry \(index)", savedAt: Int32(index)))
    }
    _ = try store.append(.init(id: "other", accountPeerId: 8, peerId: 11, messageId: 999, date: 999, text: "other"))
    let first = try store.displayPage(account: 7, peer: 11, after: nil, through: nil, limit: 200)
    try check(first.records.count == 200 && first.records.first?.id == "order-259" && first.nextCursor != nil)
    _ = try store.append(.init(id: "after-snapshot", accountPeerId: 7, peerId: 11, messageId: 999, date: 999, text: "later"))
    _ = try store.append(.init(id: "updated-after-snapshot", accountPeerId: 7, peerId: 11, messageId: 0, namespace: 0, date: 0, text: "updated", savedAt: 10000))
    let last = try store.displayPage(account: 7, peer: 11, after: first.nextCursor, through: first.through, limit: 200)
    let combined = first.records + last.records
    try check(combined.count == 260 && last.nextCursor == nil && !combined.contains { $0.id == "after-snapshot" || $0.id == "updated-after-snapshot" })
    try check(combined.last?.id == "order-0" && Set(combined.map(\.id)).count == 260)
    for index in 1..<combined.count {
        let previous = combined[index - 1], current = combined[index]
        try check(previous.date > current.date || (previous.date == current.date && (previous.messageId > current.messageId || (previous.messageId == current.messageId && previous.namespace > current.namespace))))
    }
}
let legacy = directory.appendingPathComponent("message-deleted-history-v1.json")
let first = MessageSavingRecord(id: "a", accountPeerId: 1, peerId: 3, messageId: 1, date: 1, text: "")
let duplicate = MessageSavingRecord(id: "b", accountPeerId: 1, peerId: 3, messageId: 1, date: 1, text: "", mediaPath: "media")
let other = MessageSavingRecord(id: "c", accountPeerId: 2, peerId: 3, messageId: 1, date: 1, text: "other")
let original = try JSONEncoder().encode([first, duplicate, other])
try original.write(to: legacy)
do {
    let store = try LocalDeletedMessagesDatabase(directory: directory)
    let firstPage = try store.catalogPage(account: 1, after: 0, through: nil, limit: 1)
    _ = try store.append(.init(id: "new-after-snapshot", accountPeerId: 1, peerId: 8, messageId: 8, date: 8, text: "new"))
    var pageCursor = firstPage.nextCursor
    var catalogSnapshot = firstPage.records
    while let next = pageCursor {
        let page = try store.catalogPage(account: 1, after: next, through: firstPage.through, limit: 1)
        try check(page.records.count <= 1 && page.databaseId == firstPage.databaseId)
        catalogSnapshot += page.records
        pageCursor = page.nextCursor
    }
    try check(catalogSnapshot.count == 1 && catalogSnapshot.first?.peerId == 3)
    let one = try catalog(store, account: 1, search: "")
    try check(one.count == 2 && one.first(where: { $0.peer == 3 })?.count == 1)
    try check(try catalog(store, account: 1, search: "other").first?.matchesSearch == false)
    try check(try catalog(store, account: 2, search: "OTHER").first?.matchesSearch == true)
    _ = try store.append(.init(id: "russian", accountPeerId: 1, peerId: 4, messageId: 9, date: 9, text: "Привет", authorName: "Марина"))
    try check(try catalog(store, account: 1, search: "марина").first(where: { $0.peer == 4 })?.matchesSearch == true)
    try check(try catalog(store, account: 2, search: "марина").count == 1)
    try check(store.preview(account: 1, peer: 3, limit: 20).first?.mediaPath == "media")
    try check(store.preview(account: 2, peer: 3, limit: 20).count == 1)
    try check(store.updateMediaPath(account: 1, peer: 3, namespace: 0, message: 2, path: "early") == false)
    for index in 2...5102 {
        _ = try store.append(.init(id: "\(index)", accountPeerId: 1, peerId: 3, messageId: Int32(index), date: Int32(index), text: "value \(index)"))
    }
    try check(store.preview(account: 1, peer: 3, limit: 20).count == 20)
    var cursor: Int64?
    var count = 0
    repeat {
        let page = try store.page(account: 1, peer: 3, after: cursor ?? 0, limit: 200)
        count += page.records.count
        cursor = page.nextCursor
    } while cursor != nil
    try check(count == 5102)
    let initial = try store.page(account: 1, peer: 3, after: 0, limit: 4)
    _ = try store.append(.init(id: "new-version", accountPeerId: 1, peerId: 3, messageId: 1, date: 1, text: "latest"))
    _ = try store.append(.init(id: "new-message", accountPeerId: 1, peerId: 3, messageId: 6000, date: 6000, text: "new"))
    var snapshotCount = initial.records.count
    var snapshotCursor = initial.nextCursor
    while let value = snapshotCursor {
        let next = try store.page(account: 1, peer: 3, after: value, through: initial.through, limit: 200)
        try check(!next.records.contains(where: { $0.messageId == 6000 }))
        snapshotCount += next.records.count
        snapshotCursor = next.nextCursor
    }
    try check(snapshotCount == 5102)
    var latestCursor: Int64?
    var latestCount = 0
    var versions = [String]()
    repeat {
        let next = try store.page(account: 1, peer: 3, after: latestCursor ?? 0, limit: 200)
        versions += next.records.filter { $0.messageId == 1 }.map(\.text)
        latestCount += next.records.count
        latestCursor = next.nextCursor
    } while latestCursor != nil
    try check(latestCount == 5103 && versions == ["latest"])
    let page = try store.page(account: 1, peer: 3, after: 0, limit: 4)
    try check(page.records.first(where: { $0.messageId == 2 })?.mediaPath == "early")
    try check(try Data(contentsOf: legacy) == original)
    let legacyNew = MessageSavingRecord(id: "legacy-new", accountPeerId: 2, peerId: 3, messageId: 2, date: 2, text: "legacy new")
    let newLegacy = try JSONEncoder().encode([first, duplicate, other, legacyNew])
    try newLegacy.write(to: legacy, options: .atomic)
    try check(store.refreshLegacy())
    try check(!store.refreshLegacy())
    try check(store.preview(account: 2, peer: 3, limit: 20).count == 2)
    let staleLegacy = try JSONEncoder().encode([first])
    try staleLegacy.write(to: legacy, options: .atomic)
    store.afterLegacyRead = { try newLegacy.write(to: legacy, options: .atomic) }
    do {
        _ = try store.refreshLegacy()
        throw TestFailure.failed
    } catch is TestFailure { throw TestFailure.failed } catch {}
    store.afterLegacyRead = nil
    _ = try store.refreshLegacy()
    try check(store.preview(account: 2, peer: 3, limit: 20).count == 2)
    try check(try Data(contentsOf: legacy) == newLegacy)
    let a1 = MessageSavingRecord(id: "event-a1", accountPeerId: 3, peerId: 3, messageId: 20, date: 10, text: "A")
    let b = MessageSavingRecord(id: "event-b", accountPeerId: 3, peerId: 3, messageId: 20, date: 10, text: "B")
    let a2 = MessageSavingRecord(id: "event-a2", accountPeerId: 3, peerId: 3, messageId: 20, date: 10, text: "A")
    try check(store.append(a1))
    try check(store.updateMediaPath(account: 3, peer: 3, namespace: 0, message: 20, path: "saved-media"))
    try check(store.append(b))
    try check(store.append(a2))
    try check(!store.append(a2))
    let latest = try store.page(account: 3, peer: 3, after: 0, limit: 2)
    try check(latest.records.count == 1 && latest.records[0].id == "event-a2")
    try check(latest.records[0].mediaPath == "saved-media")
    let snapshot = try JSONEncoder().encode([first, duplicate, other, legacyNew, a1, b, a2])
    try snapshot.write(to: legacy, options: .atomic)
    _ = try store.refreshLegacy()
    let replayed = try store.page(account: 3, peer: 3, after: 0, limit: 2)
    try check(replayed.records.count == 1 && replayed.records[0].id == "event-a2")
    try check(replayed.sequences == latest.sequences && replayed.databaseId == latest.databaseId)
}
do {
    let store = try LocalDeletedMessagesDatabase(directory: directory)
    try check(store.preview(account: 1, peer: 3, limit: 1).first?.messageId == 6000)
    try check(store.page(account: 1, peer: 3, after: 0, limit: 10).records.count == 10)
}
let bad = directory.appendingPathComponent("bad")
try FileManager.default.createDirectory(at: bad, withIntermediateDirectories: true)
let corrupt = bad.appendingPathComponent("message-deleted-history-v1.json")
try Data("invalid".utf8).write(to: corrupt)
do {
    _ = try LocalDeletedMessagesDatabase(directory: bad)
    throw TestFailure.failed
} catch is DecodingError {}
try check(try Data(contentsOf: corrupt) == Data("invalid".utf8))
let previousDirectory = directory.appendingPathComponent("previous")
try FileManager.default.createDirectory(at: previousDirectory, withIntermediateDirectories: true)
var previousDatabase: OpaquePointer?
let previousPath = previousDirectory.appendingPathComponent("message-deleted-history-v2.sqlite3").path
try check(sqlite3_open(previousPath, &previousDatabase) == SQLITE_OK)
try check(sqlite3_exec(previousDatabase, "create table records (account integer not null, peer integer not null, namespace integer not null, message integer not null, text blob not null, date integer not null, payload blob not null, media text, unique(account, peer, namespace, message, text))", nil, nil, nil) == SQLITE_OK)
var insert: OpaquePointer?
try check(sqlite3_prepare_v2(previousDatabase, "insert into records values (1,3,0,1,?,1,?,?)", -1, &insert, nil) == SQLITE_OK)
let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
try check(sqlite3_bind_zeroblob(insert, 1, 0) == SQLITE_OK)
let v2record = MessageSavingRecord(id: "v2-B", accountPeerId: 1, peerId: 3, messageId: 1, date: 1, text: "B", savedAt: 200)
let encodedFirst = try JSONEncoder().encode(v2record)
try check(encodedFirst.withUnsafeBytes { sqlite3_bind_blob(insert, 2, $0.baseAddress, Int32($0.count), transient) } == SQLITE_OK)
try check(sqlite3_bind_text(insert, 3, "old-media", -1, transient) == SQLITE_OK)
try check(sqlite3_step(insert) == SQLITE_DONE)
sqlite3_finalize(insert)
try check(sqlite3_close(previousDatabase) == SQLITE_OK)
let oldLegacy = MessageSavingRecord(id: "legacy-A", accountPeerId: 1, peerId: 3, messageId: 1, date: 1, text: "A", savedAt: 100, mediaPath: "older-media")
let previousLegacy = previousDirectory.appendingPathComponent("message-deleted-history-v1.json")
let previousLegacyData = try JSONEncoder().encode([oldLegacy])
try previousLegacyData.write(to: previousLegacy, options: .atomic)
do {
    let migrated = try LocalDeletedMessagesDatabase(directory: previousDirectory)
    let page = try migrated.page(account: 1, peer: 3, after: 0, limit: 2)
    try check(page.records.count == 1 && page.records[0].text == "B" && page.records[0].mediaPath == "old-media")
    let identity = page.databaseId
    try previousLegacyData.write(to: previousLegacy, options: .atomic)
    _ = try migrated.refreshLegacy()
    try check(try migrated.page(account: 1, peer: 3, after: 0, limit: 2).records.first?.text == "B")
    let sameTimeLegacy = MessageSavingRecord(id: "legacy-tie", accountPeerId: 1, peerId: 3, messageId: 1, date: 1, text: "A-tie", savedAt: 200)
    try JSONEncoder().encode([oldLegacy, sameTimeLegacy]).write(to: previousLegacy, options: .atomic)
    _ = try migrated.refreshLegacy()
    try check(try migrated.page(account: 1, peer: 3, after: 0, limit: 2).records.first?.text == "B")
    _ = try migrated.append(.init(id: "new-event", accountPeerId: 1, peerId: 3, messageId: 1, date: 1, text: "later", savedAt: 300))
    let latest = try migrated.page(account: 1, peer: 3, after: 0, limit: 2)
    try check(latest.records.first?.text == "later" && latest.records.first?.mediaPath == "old-media")
    try check(latest.databaseId == identity)
}
do {
    let reopened = try LocalDeletedMessagesDatabase(directory: previousDirectory)
    try check(try reopened.page(account: 1, peer: 3, after: 0, limit: 2).records.first?.text == "later")
}
let recover = directory.appendingPathComponent("recover")
try FileManager.default.createDirectory(at: recover, withIntermediateDirectories: true)
let recoverLegacy = recover.appendingPathComponent("message-deleted-history-v1.json")
try Data("invalid".utf8).write(to: recoverLegacy)
let journal = LocalDeletedMessagesJournal()
journal.start(in: recover)
journal.append(first)
journal.updateMediaPath(account: 1, peer: 3, namespace: 0, message: 1, path: "queued")
try check(!journal.flush())
if case .success = journal.records(account: 1, peer: 3) { throw TestFailure.failed }
if case .success = journal.page(account: 1, peer: 3, after: 12) { throw TestFailure.failed }
try JSONEncoder().encode([MessageSavingRecord]()).write(to: recoverLegacy)
journal.retry()
try check(journal.flush())
if case let .success(records) = journal.records(account: 1, peer: 3) {
    try check(records.count == 1 && records[0].mediaPath == "queued")
} else { throw TestFailure.failed }
if case let .success(page) = journal.page(account: 1, peer: 3, after: 12) {
    try check(page.records.isEmpty && page.nextCursor == nil)
} else { throw TestFailure.failed }
let backupDirectory = directory.appendingPathComponent("backup")
try FileManager.default.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
let backup = LocalDeletedMessagesJournal()
backup.start(in: backupDirectory)
backup.append(.init(id: "one", accountPeerId: 1, peerId: 1, messageId: 1, date: 1, text: "old"))
backup.append(.init(id: "two", accountPeerId: 1, peerId: 1, messageId: 1, date: 1, text: "new", savedAt: 2))
backup.append(.init(id: "other", accountPeerId: 2, peerId: 1, messageId: 1, date: 1, text: "private"))
try check(backup.flush())
let firstBackup = try backup.backupPage(account: 1, limit: 1).get()
try check(firstBackup.records.map(\.id) == ["one"] && firstBackup.nextCursor != nil)
let secondBackup = try backup.backupPage(account: 1, after: firstBackup.nextCursor, through: firstBackup.through, revision: firstBackup.revision, limit: 1).get()
try check(secondBackup.records.map(\.id) == ["two"] && secondBackup.revision == firstBackup.revision)
backup.append(.init(id: "three", accountPeerId: 1, peerId: 2, messageId: 3, date: 3, text: "after snapshot"))
try check(backup.flush())
if case .success = backup.backupPage(account: 1, after: secondBackup.nextCursor, through: firstBackup.through, revision: firstBackup.revision, limit: 1) { throw TestFailure.failed }
let attachments = backupDirectory.appendingPathComponent("Saved Attachments")
try FileManager.default.createDirectory(at: attachments, withIntermediateDirectories: true)
let media = attachments.appendingPathComponent("photo.dat")
try Data("photo content".utf8).write(to: media)
backup.append(.init(id: "with-media", accountPeerId: 1, peerId: 2, messageId: 4, date: 4, text: "photo", mediaPath: media.path))
try check(backup.flush())
let editJournal = LocalEditHistoryJournal()
editJournal.start(in: backupDirectory)
editJournal.append(.init(id: "edit", accountPeerId: 1, peerId: 2, messageId: 4, date: 4, text: "before", kind: .edited))
editJournal.append(.init(id: "foreign-edit", accountPeerId: 2, peerId: 2, messageId: 4, date: 4, text: "foreign", kind: .edited))
let exportURL = backupDirectory.appendingPathComponent("export")
let exported = try LocalMessageBackupExporter.export(account: 1, to: exportURL, attachmentsRoot: attachments, deleted: backup, edits: editJournal, isPeerAllowed: { _ in true }, isAllowed: { true }, validatePublication: {})
try check(exported == 5)
let exportedRecords = try JSONDecoder().decode([MessageSavingRecord].self, from: Data(contentsOf: exportURL.appendingPathComponent("records.json")))
try check(Set(exportedRecords.map(\.id)) == Set(["one", "two", "three", "with-media", "edit"]))
try check(try Data(contentsOf: exportURL.appendingPathComponent("Saved Attachments/photo.dat")) == Data("photo content".utf8))
let refusedURL = backupDirectory.appendingPathComponent("refused")
do {
    _ = try LocalMessageBackupExporter.export(account: 1, to: refusedURL, attachmentsRoot: attachments, deleted: backup, edits: editJournal, isPeerAllowed: { _ in true }, isAllowed: { false }, validatePublication: {})
    throw TestFailure.failed
} catch LocalMessageBackupExporter.ExportError.accessChanged {}
try check(!FileManager.default.fileExists(atPath: refusedURL.path))
let hiddenURL = backupDirectory.appendingPathComponent("hidden-export")
do {
    _ = try LocalMessageBackupExporter.export(account: 1, to: hiddenURL, attachmentsRoot: attachments, deleted: backup, edits: editJournal, isPeerAllowed: { $0 != 2 }, isAllowed: { true }, validatePublication: {})
    throw TestFailure.failed
} catch LocalMessageBackupExporter.ExportError.peerUnavailable {}
try check(!FileManager.default.fileExists(atPath: hiddenURL.path))
let changingURL = backupDirectory.appendingPathComponent("changing")
var checks = 0
do {
    _ = try LocalMessageBackupExporter.export(account: 1, to: changingURL, attachmentsRoot: attachments, deleted: backup, edits: editJournal, isPeerAllowed: { _ in true }, isAllowed: {
        checks += 1
        if checks == 3 {
            backup.append(.init(id: "concurrent", accountPeerId: 1, peerId: 1, messageId: 10, date: 10, text: "new"))
            _ = backup.flush()
        }
        return true
    }, validatePublication: {})
    throw TestFailure.failed
} catch LocalMessageBackupExporter.ExportError.archiveChanged {}
try check(!FileManager.default.fileExists(atPath: changingURL.path))
let cancelledAtPublish = backupDirectory.appendingPathComponent("cancelled-at-publish")
var allowedAtPublish = true
var publicationAttempted = false
do {
    _ = try LocalMessageBackupExporter.export(account: 1, to: cancelledAtPublish, attachmentsRoot: attachments, deleted: backup, edits: editJournal, isPeerAllowed: { _ in true }, isAllowed: { allowedAtPublish }, validatePublication: {
        precondition(Thread.isMainThread)
        publicationAttempted = true
        allowedAtPublish = false
        if !allowedAtPublish { throw LocalMessageBackupExporter.ExportError.accessChanged }
    })
    throw TestFailure.failed
} catch LocalMessageBackupExporter.ExportError.accessChanged {}
try check(publicationAttempted && !FileManager.default.fileExists(atPath: cancelledAtPublish.path))
let backgroundURL = backupDirectory.appendingPathComponent("background-export")
let backgroundDone = DispatchSemaphore(value: 0)
var backgroundError: Error?
DispatchQueue.global(qos: .utility).async {
    do {
        _ = try LocalMessageBackupExporter.export(account: 1, to: backgroundURL, attachmentsRoot: attachments, deleted: backup, edits: editJournal, isPeerAllowed: { _ in true }, isAllowed: { true }, validatePublication: { precondition(Thread.isMainThread) })
    } catch { backgroundError = error }
    backgroundDone.signal()
}
let backgroundDeadline = Date().addingTimeInterval(10)
while backgroundDone.wait(timeout: .now()) != .success {
    guard Date() < backgroundDeadline else { throw TestFailure.failed }
    _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
}
if let backgroundError { throw backgroundError }
try check(FileManager.default.fileExists(atPath: backgroundURL.appendingPathComponent("records.json").path))
let symlink = attachments.appendingPathComponent("link.dat")
try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: media)
backup.append(.init(id: "symlink", accountPeerId: 1, peerId: 1, messageId: 11, date: 11, text: "link", mediaPath: symlink.path))
try check(backup.flush())
let symlinkURL = backupDirectory.appendingPathComponent("symlink-export")
do {
    _ = try LocalMessageBackupExporter.export(account: 1, to: symlinkURL, attachmentsRoot: attachments, deleted: backup, edits: editJournal, isPeerAllowed: { _ in true }, isAllowed: { true }, validatePublication: {})
    throw TestFailure.failed
} catch LocalMessageBackupExporter.ExportError.attachmentUnavailable {}
try check(!FileManager.default.fileExists(atPath: symlinkURL.path))
let clearDirectory = directory.appendingPathComponent("clear")
try FileManager.default.createDirectory(at: clearDirectory, withIntermediateDirectories: true)
let clearLegacy = clearDirectory.appendingPathComponent("message-deleted-history-v1.json")
let clearA = MessageSavingRecord(id: "clear-a", accountPeerId: 1, peerId: 3, messageId: 1, date: 1, text: "first", mediaPath: "shared")
let clearB = MessageSavingRecord(id: "clear-b", accountPeerId: 1, peerId: 4, messageId: 2, date: 2, text: "second", mediaPath: "shared")
let clearOther = MessageSavingRecord(id: "clear-other", accountPeerId: 2, peerId: 3, messageId: 1, date: 1, text: "other", mediaPath: "shared")
try JSONEncoder().encode([clearA, clearB, clearOther]).write(to: clearLegacy, options: .atomic)
do {
    let store = try LocalDeletedMessagesDatabase(directory: clearDirectory)
    _ = try store.updateMediaPath(account: 1, peer: 3, namespace: 0, message: 9, path: "pending")
    let originalSequence = try store.page(account: 1, peer: 3, after: 0, limit: 10).sequences.first!
    try store.clear(account: 1, peers: [3])
    try check(try store.preview(account: 1, peer: 3, limit: 10).isEmpty)
    try check(try store.preview(account: 1, peer: 4, limit: 10).count == 1)
    try check(try store.preview(account: 2, peer: 3, limit: 10).count == 1)
    try JSONEncoder().encode([clearA, clearB, clearOther]).write(to: clearLegacy, options: .atomic)
    _ = try store.refreshLegacy()
    try check(try store.preview(account: 1, peer: 3, limit: 10).isEmpty)
    _ = try store.append(.init(id: "new-after-clear", accountPeerId: 1, peerId: 3, messageId: 9, date: 3, text: "new"))
    try check(try store.preview(account: 1, peer: 3, limit: 10).first?.mediaPath == nil)
    try check(try store.page(account: 1, peer: 3, after: 0, limit: 10).sequences.first! > originalSequence)
    try store.clear(account: 1, peers: nil)
}
do {
    let reopened = try LocalDeletedMessagesDatabase(directory: clearDirectory)
    try JSONEncoder().encode([clearA, clearB, clearOther]).write(to: clearLegacy, options: .atomic)
    _ = try reopened.refreshLegacy()
    try check(try reopened.preview(account: 1, peer: 3, limit: 10).isEmpty)
    try check(try reopened.preview(account: 1, peer: 4, limit: 10).isEmpty)
    try check(try reopened.preview(account: 2, peer: 3, limit: 10).count == 1)
    _ = try reopened.append(.init(id: "later", accountPeerId: 1, peerId: 3, messageId: 1, date: 4, text: "later"))
    try check(try reopened.preview(account: 1, peer: 3, limit: 10).first?.text == "later")
}
let singleDirectory = directory.appendingPathComponent("single")
try FileManager.default.createDirectory(at: singleDirectory, withIntermediateDirectories: true)
let singleLegacy = singleDirectory.appendingPathComponent("message-deleted-history-v1.json")
let singleA = MessageSavingRecord(id: "one", accountPeerId: 1, peerId: 3, messageId: 1, date: 1, text: "one", savedAt: 1)
let singleB = MessageSavingRecord(id: "two", accountPeerId: 1, peerId: 3, messageId: 1, date: 1, text: "two", savedAt: 2)
try JSONEncoder().encode([singleA, singleB, clearOther]).write(to: singleLegacy, options: .atomic)
do {
    let store = try LocalDeletedMessagesDatabase(directory: singleDirectory)
    try store.remove(account: 1, peer: 3, namespace: 0, message: 1, eventId: "two")
    try check(try store.preview(account: 1, peer: 3, limit: 10).first?.id == "one")
    try check(try store.preview(account: 2, peer: 3, limit: 10).count == 1)
    try JSONEncoder().encode([singleA, singleB, clearOther]).write(to: singleLegacy, options: .atomic)
    _ = try store.refreshLegacy()
    try check(try store.preview(account: 1, peer: 3, limit: 10).first?.id == "one")
}
let sequenceDirectory = directory.appendingPathComponent("sequence-after-clear")
try FileManager.default.createDirectory(at: sequenceDirectory, withIntermediateDirectories: true)
do {
    let store = try LocalDeletedMessagesDatabase(directory: sequenceDirectory)
    _ = try store.append(.init(id: "before", accountPeerId: 1, peerId: 3, messageId: 1, date: 1, text: "before"))
    let before = try store.page(account: 1, peer: 3, after: 0, limit: 10).sequences.first!
    try store.clear(account: 1, peers: nil)
    _ = try store.append(.init(id: "after", accountPeerId: 1, peerId: 3, messageId: 2, date: 2, text: "after"))
    let after = try store.page(account: 1, peer: 3, after: 0, limit: 10).sequences.first!
    try check(after > before)
}
let boundaryDirectory = directory.appendingPathComponent("clear-snapshot")
try FileManager.default.createDirectory(at: boundaryDirectory, withIntermediateDirectories: true)
do {
    let store = try LocalDeletedMessagesDatabase(directory: boundaryDirectory)
    _ = try store.append(.init(id: "shown", accountPeerId: 1, peerId: 3, messageId: 1, date: 1, text: "shown"))
    _ = try store.append(.init(id: "filtered", accountPeerId: 1, peerId: 4, messageId: 2, date: 2, text: "filtered"))
    let through = try store.catalogPage(account: 1, after: 0, through: nil, limit: 128).through
    _ = try store.append(.init(id: "new", accountPeerId: 1, peerId: 3, messageId: 3, date: 3, text: "new"))
    _ = try store.updateMediaPath(account: 1, peer: 3, namespace: 0, message: 4, path: "new-pending")
    try store.clear(account: 1, peers: [3], through: through)
    try check(try store.preview(account: 1, peer: 3, limit: 10).map(\.id) == ["new"])
    try check(try store.preview(account: 1, peer: 4, limit: 10).map(\.id) == ["filtered"])
    _ = try store.append(.init(id: "pending-arrival", accountPeerId: 1, peerId: 3, messageId: 4, date: 4, text: "pending"))
    try check(try store.preview(account: 1, peer: 3, limit: 10).first?.mediaPath == "new-pending")
}
let historicalSearchPage = try backup.searchPage(account: 1, after: nil, through: nil).get()
try check(historicalSearchPage.records.contains { $0.id == "one" } && historicalSearchPage.records.contains { $0.id == "two" })
let emojiMatch = MessageSavingRecord(id: "emoji", accountPeerId: 7, peerId: 42, messageId: 1, date: 1, text: "Hi 🐈")
let noEmoji = MessageSavingRecord(id: "plain", accountPeerId: 7, peerId: 42, messageId: 2, date: 2, text: "Hi there")
try check(LocalDeletedMessagesJournal.CatalogAccumulator.matches(record: emojiMatch, search: "🐈"))
try check(!LocalDeletedMessagesJournal.CatalogAccumulator.matches(record: noEmoji, search: "🐈"))
let searchRows = (1...230).map { n in MessageSavingRecord(id: "r\(n)", accountPeerId: 7, peerId: n <= 210 ? 99 : 42, messageId: Int32(n), date: Int32(n), text: "Café brilliant voyage", authorName: "Marina") }
let searchPage = LocalDeletedMessagesJournal.CatalogPage(records: searchRows, nextCursor: nil, through: 230, databaseId: "fixture")
let search = LocalDeletedMessagesJournal.scanMatches(search: "cafe br", allowedPeers: [42], through: 230, databaseId: "fixture", fetch: { _, _ in .success(searchPage) }, isCancelled: { false })
if case let .success(records)? = search { try check(records.count == 20 && records.first?.id == "r230" && records.allSatisfy { $0.peerId == 42 }) } else { throw TestFailure.failed }
let allMatches = LocalDeletedMessagesJournal.scanMatches(search: "mari voy", allowedPeers: [42, 99], through: 230, databaseId: "fixture", fetch: { _, _ in .success(searchPage) }, isCancelled: { false })
if case let .success(records)? = allMatches { try check(records.count == 200 && records.first?.id == "r230" && records.last?.id == "r31") } else { throw TestFailure.failed }
let changedSearch = LocalDeletedMessagesJournal.scanMatches(search: "cafe", allowedPeers: [42], through: 230, databaseId: "wrong", fetch: { _, _ in .success(searchPage) }, isCancelled: { false })
if case .success? = changedSearch { throw TestFailure.failed }
let cancelledSearch = LocalDeletedMessagesJournal.scanMatches(search: "cafe", allowedPeers: [42], through: 230, databaseId: "fixture", fetch: { _, _ in .success(searchPage) }, isCancelled: { true })
try check(cancelledSearch == nil)
print("local deleted store synthetic tests passed")
