import Foundation
import SQLite3
import TelegramCore

installSyntheticLegacyParser()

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
let substringRecord = MessageSavingRecord(id: "substring", accountPeerId: 7, peerId: 42, messageId: 1, date: 1, text: "Smart phone", authorName: "Marina")
try check(LocalDeletedMessagesJournal.CatalogAccumulator.matches(record: substringRecord, search: "ART"))
try check(LocalDeletedMessagesJournal.CatalogAccumulator.matches(record: substringRecord, search: "ARI"))
try check(LocalDeletedMessagesJournal.CatalogAccumulator.matches(record: substringRecord, search: "pho sma"))
try check(!LocalDeletedMessagesJournal.CatalogAccumulator.matches(record: substringRecord, search: "absent"))
let cappedRows = (1...230).map { n in MessageSavingRecord(id: "cap\(n)", accountPeerId: 7, peerId: n <= 30 ? 42 : 99, messageId: Int32(n), date: Int32(n), text: "Smart phone") }
let cappedPage = LocalDeletedMessagesJournal.CatalogPage(records: cappedRows, nextCursor: nil, through: 230, databaseId: "cap")
let cappedMatches = LocalDeletedMessagesJournal.scanMatches(search: "art", allowedPeers: [42, 99], through: 230, databaseId: "cap", fetch: { _, _ in .success(cappedPage) }, isCancelled: { false })
if case let .success(records)? = cappedMatches { try check(records.count == 200 && records.allSatisfy { $0.peerId == 99 }) } else { throw TestFailure.failed }
var cappedCatalog = LocalDeletedMessagesJournal.CatalogAccumulator(search: "art")
cappedCatalog.append(cappedRows)
try check(cappedCatalog.result.first(where: { $0.peer == 42 })?.matchesSearch == true)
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
let largeEditDirectory = directory.appendingPathComponent("large-export")
try FileManager.default.createDirectory(at: largeEditDirectory, withIntermediateDirectories: true)
let manyEdits = (0..<5100).map { i in MessageSavingRecord(id: "large-\(i)", accountPeerId: 1, peerId: 4, messageId: 2, date: Int32(i), text: "v-\(i)", kind: .edited) }
try JSONEncoder().encode(manyEdits).write(to: largeEditDirectory.appendingPathComponent("message-edit-history-v1.json"))
let manyJournal = LocalEditHistoryJournal()
manyJournal.start(in: largeEditDirectory)
try check(awaitLegacy(manyJournal))
let emptyDeleted = LocalDeletedMessagesJournal()
emptyDeleted.start(in: largeEditDirectory)
try check(emptyDeleted.flush())
let largeExport = largeEditDirectory.appendingPathComponent("backup")
let totalEdits = try LocalMessageBackupExporter.export(account: 1, to: largeExport, attachmentsRoot: attachments, deleted: emptyDeleted, edits: manyJournal, isPeerAllowed: { _ in true }, isAllowed: { true }, validatePublication: {})
try check(totalEdits == 5100)
let largeRecords = try JSONDecoder().decode([MessageSavingRecord].self, from: Data(contentsOf: largeExport.appendingPathComponent("records.json")))
try check(largeRecords.count == 5100 && largeRecords.first?.id == "large-0" && largeRecords.last?.id == "large-5099")
let syntheticDirectory = directory.appendingPathComponent("synthetic")
try FileManager.default.createDirectory(at: syntheticDirectory, withIntermediateDirectories: true)
let syntheticSource = syntheticDirectory.appendingPathComponent("source.json")
try Data("[]".utf8).write(to: syntheticSource)
let syntheticFile = try FileHandle(forReadingFrom: syntheticSource)
let syntheticDeleted = LocalDeletedMessagesJournal()
let syntheticEdits = LocalEditHistoryJournal()
syntheticDeleted.start(in: syntheticDirectory)
syntheticEdits.start(in: syntheticDirectory)
try check(syntheticDeleted.flush() && syntheticEdits.flush())
let syntheticStage = try LocalMessageRestoreStage(directory: syntheticDirectory, account: 1, source: syntheticFile)
let syntheticRecords = [MessageSavingRecord(id: "synthetic-deleted", accountPeerId: 1, peerId: 1, messageId: 1, date: 1, text: "media"), MessageSavingRecord(id: "synthetic-edit", accountPeerId: 1, peerId: 1, messageId: 2, date: 1, text: "media", kind: .edited)]
_ = try syntheticStage.append(.init(identity: syntheticStage.sourceIdentity, fromOffset: 0, nextOffset: 2, fromState: .start, nextState: .trailing, complete: true, records: syntheticRecords, syntheticText: [true, true]))
_ = try syntheticStage.prepareAttachments(from: nil, to: syntheticDirectory, isAllowed: { true })
let syntheticCheckpoint = try syntheticDeleted.restoreCheckpoint(account: 1, edits: syntheticEdits)
_ = try syntheticDeleted.applyRestore(stage: syntheticStage, checkpoint: syntheticCheckpoint, mode: .merge, edits: syntheticEdits, targetDirectory: syntheticDirectory, gate: LocalMessageRestoreAccessGate(), isPeerAllowed: { _ in true }, isAllowed: { true })
for record in syntheticRecords { try check(try syntheticDeleted.isSyntheticText(record).get()) }
try check(try syntheticDeleted.records(account: 1, peer: 1).get().first?.isSyntheticText == true)
try check(syntheticEdits.edits(account: 1, peer: 1, namespace: 0, message: 2).first?.isSyntheticText == true)
let reopenedSynthetic = LocalDeletedMessagesJournal()
reopenedSynthetic.start(in: syntheticDirectory)
try check(reopenedSynthetic.flush())
for record in syntheticRecords { try check(try reopenedSynthetic.isSyntheticText(record).get()) }
let syntheticExport = syntheticDirectory.appendingPathComponent("export")
_ = try LocalMessageBackupExporter.export(account: 1, to: syntheticExport, attachmentsRoot: syntheticDirectory, deleted: syntheticDeleted, edits: syntheticEdits, isPeerAllowed: { _ in true }, isAllowed: { true }, validatePublication: {})
let json = try JSONSerialization.jsonObject(with: Data(contentsOf: syntheticExport.appendingPathComponent("records.json"))) as! [[String: Any]]
try check(json.count == 2 && json.allSatisfy { $0["isSyntheticText"] as? Bool == true })
let confirmedStage = try LocalMessageRestoreStage(directory: syntheticDirectory, account: 1, source: syntheticFile)
_ = try confirmedStage.append(.init(identity: confirmedStage.sourceIdentity, fromOffset: 0, nextOffset: 2, fromState: .start, nextState: .trailing, complete: true, records: syntheticRecords, syntheticText: [false, false]))
_ = try confirmedStage.prepareAttachments(from: nil, to: syntheticDirectory, isAllowed: { true })
let confirmedCheckpoint = try syntheticDeleted.restoreCheckpoint(account: 1, edits: syntheticEdits)
_ = try syntheticDeleted.applyRestore(stage: confirmedStage, checkpoint: confirmedCheckpoint, mode: .merge, edits: syntheticEdits, targetDirectory: syntheticDirectory, gate: LocalMessageRestoreAccessGate(), isPeerAllowed: { _ in true }, isAllowed: { true })
for record in syntheticRecords { try check(!(try syntheticDeleted.isSyntheticText(record).get())) }
try check(try syntheticDeleted.records(account: 1, peer: 1).get().first?.isSyntheticText == false)
try check(syntheticEdits.edits(account: 1, peer: 1, namespace: 0, message: 2).first?.isSyntheticText == false)
let confirmed = MessageSavingRecord(id: "confirmed", accountPeerId: 1, peerId: 3, messageId: 3, date: 3, text: "real")
let confirmedEdit = MessageSavingRecord(id: "confirmed-edit", accountPeerId: 1, peerId: 3, messageId: 4, date: 4, text: "real edit", kind: .edited)
syntheticDeleted.append(confirmed)
syntheticEdits.append(confirmedEdit)
try check(syntheticDeleted.flush() && syntheticEdits.flush())
let duplicateSyntheticStage = try LocalMessageRestoreStage(directory: syntheticDirectory, account: 1, source: syntheticFile)
_ = try duplicateSyntheticStage.append(.init(identity: duplicateSyntheticStage.sourceIdentity, fromOffset: 0, nextOffset: 2, fromState: .start, nextState: .trailing, complete: true, records: [confirmed, confirmedEdit], syntheticText: [true, true]))
_ = try duplicateSyntheticStage.prepareAttachments(from: nil, to: syntheticDirectory, isAllowed: { true })
let duplicateSyntheticCheckpoint = try syntheticDeleted.restoreCheckpoint(account: 1, edits: syntheticEdits)
_ = try syntheticDeleted.applyRestore(stage: duplicateSyntheticStage, checkpoint: duplicateSyntheticCheckpoint, mode: .merge, edits: syntheticEdits, targetDirectory: syntheticDirectory, gate: LocalMessageRestoreAccessGate(), isPeerAllowed: { _ in true }, isAllowed: { true })
try check(!(try syntheticDeleted.isSyntheticText(confirmed).get()))
try check(!(try syntheticDeleted.isSyntheticText(confirmedEdit).get()))
try check(try syntheticDeleted.records(account: 1, peer: 3).get().first?.isSyntheticText == false)
try check(syntheticEdits.edits(account: 1, peer: 3, namespace: 0, message: 4).first?.isSyntheticText == false)
let existingAttachment = syntheticDirectory.appendingPathComponent("existing.jpg")
try Data("existing attachment".utf8).write(to: existingAttachment)
let existingRecord = MessageSavingRecord(id: "existing-with-media", accountPeerId: 1, peerId: 4, messageId: 4, date: 4, text: "old", mediaPath: existingAttachment.path)
let missingRecord = MessageSavingRecord(id: "missing-attachment", accountPeerId: 1, peerId: 4, messageId: 5, date: 5, text: "missing", mediaPath: "missing.jpg")
syntheticDeleted.append(existingRecord)
try check(syntheticDeleted.flush())
let recordsOnlyStage = try LocalMessageRestoreStage(directory: syntheticDirectory, account: 1, source: syntheticFile)
_ = try recordsOnlyStage.append(.init(identity: recordsOnlyStage.sourceIdentity, fromOffset: 0, nextOffset: 2, fromState: .start, nextState: .trailing, complete: true, records: [existingRecord.withMediaPath("old.jpg"), missingRecord], syntheticText: [false, true]))
try check(try recordsOnlyStage.containsAttachments())
try recordsOnlyStage.prepareRecordsOnly(isAllowed: { true })
let recordsOnlyCheckpoint = try syntheticDeleted.restoreCheckpoint(account: 1, edits: syntheticEdits)
try syntheticDeleted.preflightRestore(stage: recordsOnlyStage, checkpoint: recordsOnlyCheckpoint, mode: .merge, gate: LocalMessageRestoreAccessGate(), isPeerAllowed: { _ in true }, isAllowed: { true })
_ = try syntheticDeleted.applyRestore(stage: recordsOnlyStage, checkpoint: recordsOnlyCheckpoint, mode: .merge, edits: syntheticEdits, targetDirectory: syntheticDirectory, gate: LocalMessageRestoreAccessGate(), isPeerAllowed: { _ in true }, isAllowed: { true })
let recordsOnlyResult = try syntheticDeleted.records(account: 1, peer: 4).get()
try check(recordsOnlyResult.first { $0.id == existingRecord.id }?.mediaPath == existingAttachment.path)
try check(recordsOnlyResult.first { $0.id == missingRecord.id }?.mediaPath == nil)
try check(try syntheticDeleted.missingAttachmentName(missingRecord).get() == "missing.jpg")
try check(try syntheticDeleted.isSyntheticText(missingRecord).get())
let recordsOnlyExport = syntheticDirectory.appendingPathComponent("records-only-export")
_ = try LocalMessageBackupExporter.export(account: 1, to: recordsOnlyExport, attachmentsRoot: syntheticDirectory, deleted: syntheticDeleted, edits: syntheticEdits, isPeerAllowed: { _ in true }, isAllowed: { true }, validatePublication: {})
let recordsOnlyJSON = try JSONSerialization.jsonObject(with: Data(contentsOf: recordsOnlyExport.appendingPathComponent("records.json"))) as! [[String: Any]]
try check(recordsOnlyJSON.first { $0["id"] as? String == missingRecord.id }?["mediaPath"] as? String == "missing.jpg")
try check(try Data(contentsOf: recordsOnlyExport.appendingPathComponent("Saved Attachments/existing.jpg")) == Data("existing attachment".utf8))
let mixedRoot = directory.appendingPathComponent("mixed")
let mixedSource = mixedRoot.appendingPathComponent("source")
let mixedTarget = mixedRoot.appendingPathComponent("target")
try FileManager.default.createDirectory(at: mixedSource, withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: mixedTarget, withIntermediateDirectories: true)
try Data("available file".utf8).write(to: mixedSource.appendingPathComponent("available.jpg"))
let mixedDeleted = LocalDeletedMessagesJournal()
let mixedEdits = LocalEditHistoryJournal()
mixedDeleted.start(in: mixedRoot)
mixedEdits.start(in: mixedRoot)
try check(mixedDeleted.flush() && mixedEdits.flush())
let mixedExistingPath = mixedTarget.appendingPathComponent("existing-media.jpg")
try Data("existing media".utf8).write(to: mixedExistingPath)
let mixedExisting = MessageSavingRecord(id: "existing-missing", accountPeerId: 1, peerId: 7, messageId: 3, date: 3, text: "existing", mediaPath: mixedExistingPath.path)
mixedDeleted.append(mixedExisting)
try check(mixedDeleted.flush())
let mixedStage = try LocalMessageRestoreStage(directory: mixedRoot, account: 1, source: syntheticFile)
let mixedRecords = [MessageSavingRecord(id: "available", accountPeerId: 1, peerId: 7, messageId: 1, date: 1, text: "available", mediaPath: "available.jpg"), MessageSavingRecord(id: "absent", accountPeerId: 1, peerId: 7, messageId: 2, date: 2, text: "absent", mediaPath: "absent.jpg"), mixedExisting.withMediaPath("absent.jpg")]
_ = try mixedStage.append(.init(identity: mixedStage.sourceIdentity, fromOffset: 0, nextOffset: 2, fromState: .start, nextState: .trailing, complete: true, records: mixedRecords))
let mixedCheckpoint = try mixedDeleted.restoreCheckpoint(account: 1, edits: mixedEdits)
try mixedStage.inspectAttachments(from: mixedSource, to: mixedTarget, isAllowed: { true })
try mixedDeleted.preflightRestore(stage: mixedStage, checkpoint: mixedCheckpoint, mode: .merge, gate: LocalMessageRestoreAccessGate(), isPeerAllowed: { _ in true }, isAllowed: { true })
try check(try mixedStage.prepareAttachments(from: mixedSource, to: mixedTarget, isAllowed: { true }) == 1)
try check(try mixedStage.missingAttachmentCount() == 1)
_ = try mixedDeleted.applyRestore(stage: mixedStage, checkpoint: mixedCheckpoint, mode: .merge, edits: mixedEdits, targetDirectory: mixedTarget, gate: LocalMessageRestoreAccessGate(), isPeerAllowed: { _ in true }, isAllowed: { true })
let mixedResult = try mixedDeleted.records(account: 1, peer: 7).get()
try check(mixedResult.first { $0.id == "available" }?.mediaPath != nil)
try check(mixedResult.first { $0.id == "absent" }?.mediaPath == nil)
try check(mixedResult.first { $0.id == mixedExisting.id }?.mediaPath == mixedExistingPath.path)
try check(try mixedDeleted.missingAttachmentName(mixedRecords[1]).get() == "absent.jpg")
let mixedExport = mixedRoot.appendingPathComponent("export")
_ = try LocalMessageBackupExporter.export(account: 1, to: mixedExport, attachmentsRoot: mixedTarget, deleted: mixedDeleted, edits: mixedEdits, isPeerAllowed: { _ in true }, isAllowed: { true }, validatePublication: {})
let exportedMixed = try JSONDecoder().decode([MessageSavingRecord].self, from: Data(contentsOf: mixedExport.appendingPathComponent("records.json"))).map { record in
    record.withMediaPath(record.mediaPath.map { URL(fileURLWithPath: $0).lastPathComponent })
}
let secondRoot = mixedRoot.appendingPathComponent("second")
try FileManager.default.createDirectory(at: secondRoot, withIntermediateDirectories: true)
let secondDeleted = LocalDeletedMessagesJournal()
let secondEdits = LocalEditHistoryJournal()
secondDeleted.start(in: secondRoot)
secondEdits.start(in: secondRoot)
try check(secondDeleted.flush() && secondEdits.flush())
let secondStage = try LocalMessageRestoreStage(directory: secondRoot, account: 1, source: syntheticFile)
_ = try secondStage.append(.init(identity: secondStage.sourceIdentity, fromOffset: 0, nextOffset: 2, fromState: .start, nextState: .trailing, complete: true, records: exportedMixed))
let secondCheckpoint = try secondDeleted.restoreCheckpoint(account: 1, edits: secondEdits)
let exportedAttachments = mixedExport.appendingPathComponent("Saved Attachments")
try secondStage.inspectAttachments(from: exportedAttachments, to: secondRoot, isAllowed: { true })
try secondDeleted.preflightRestore(stage: secondStage, checkpoint: secondCheckpoint, mode: .merge, gate: LocalMessageRestoreAccessGate(), isPeerAllowed: { _ in true }, isAllowed: { true })
try check(try secondStage.prepareAttachments(from: exportedAttachments, to: secondRoot, isAllowed: { true }) == 2)
try check(try secondStage.missingAttachmentCount() == 1)
_ = try secondDeleted.applyRestore(stage: secondStage, checkpoint: secondCheckpoint, mode: .merge, edits: secondEdits, targetDirectory: secondRoot, gate: LocalMessageRestoreAccessGate(), isPeerAllowed: { _ in true }, isAllowed: { true })
let secondResult = try secondDeleted.records(account: 1, peer: 7).get()
let secondAvailable = secondResult.first { $0.id == "available" }!
try check(try Data(contentsOf: URL(fileURLWithPath: secondAvailable.mediaPath!)) == Data("available file".utf8))
try check(secondResult.first { $0.id == "absent" }?.mediaPath == nil)
try check(try Data(contentsOf: URL(fileURLWithPath: secondResult.first { $0.id == mixedExisting.id }!.mediaPath!)) == Data("existing media".utf8))
try check(try secondDeleted.missingAttachmentName(mixedRecords[1]).get() == "absent.jpg")
let noFolderBundle = mixedRoot.appendingPathComponent("empty-bundle")
try FileManager.default.createDirectory(at: noFolderBundle, withIntermediateDirectories: false)
let noFolderPath = noFolderBundle.appendingPathComponent("Saved Attachments")
let noFolderStage = try LocalMessageRestoreStage(directory: mixedRoot, account: 1, source: syntheticFile)
let noFolderRecord = MessageSavingRecord(id: "missing-folder", accountPeerId: 1, peerId: 7, messageId: 8, date: 8, text: "retained", mediaPath: "not-present.jpg")
_ = try noFolderStage.append(.init(identity: noFolderStage.sourceIdentity, fromOffset: 0, nextOffset: 2, fromState: .start, nextState: .trailing, complete: true, records: [noFolderRecord]))
let noFolderCheckpoint = try mixedDeleted.restoreCheckpoint(account: 1, edits: mixedEdits)
try noFolderStage.inspectAttachments(from: noFolderPath, to: mixedTarget, isAllowed: { true })
try mixedDeleted.preflightRestore(stage: noFolderStage, checkpoint: noFolderCheckpoint, mode: .merge, gate: LocalMessageRestoreAccessGate(), isPeerAllowed: { _ in true }, isAllowed: { true })
try check(try noFolderStage.prepareAttachments(from: noFolderPath, to: mixedTarget, isAllowed: { true }) == 0)
try check(try noFolderStage.missingAttachmentCount() == 1)
_ = try mixedDeleted.applyRestore(stage: noFolderStage, checkpoint: noFolderCheckpoint, mode: .merge, edits: mixedEdits, targetDirectory: mixedTarget, gate: LocalMessageRestoreAccessGate(), isPeerAllowed: { _ in true }, isAllowed: { true })
try check(try mixedDeleted.missingAttachmentName(noFolderRecord).get() == "not-present.jpg")
let appearingFolderStage = try LocalMessageRestoreStage(directory: mixedRoot, account: 1, source: syntheticFile)
_ = try appearingFolderStage.append(.init(identity: appearingFolderStage.sourceIdentity, fromOffset: 0, nextOffset: 2, fromState: .start, nextState: .trailing, complete: true, records: [noFolderRecord]))
try appearingFolderStage.inspectAttachments(from: noFolderPath, to: mixedTarget, isAllowed: { true })
try FileManager.default.createDirectory(at: noFolderPath, withIntermediateDirectories: false)
do {
    _ = try appearingFolderStage.prepareAttachments(from: noFolderPath, to: mixedTarget, isAllowed: { true })
    throw TestFailure.failed
} catch LocalMessageRestoreStage.Failure.sourceChanged {}
try FileManager.default.removeItem(at: noFolderPath)
try FileManager.default.createSymbolicLink(atPath: noFolderPath.path, withDestinationPath: "nonexistent")
let symlinkFolderStage = try LocalMessageRestoreStage(directory: mixedRoot, account: 1, source: syntheticFile)
_ = try symlinkFolderStage.append(.init(identity: symlinkFolderStage.sourceIdentity, fromOffset: 0, nextOffset: 2, fromState: .start, nextState: .trailing, complete: true, records: [noFolderRecord]))
do {
    try symlinkFolderStage.inspectAttachments(from: noFolderPath, to: mixedTarget, isAllowed: { true })
    throw TestFailure.failed
} catch LocalMessageRestoreStage.Failure.attachmentUnavailable {}
try FileManager.default.removeItem(at: noFolderPath)
let changedStage = try LocalMessageRestoreStage(directory: mixedRoot, account: 1, source: syntheticFile)
_ = try changedStage.append(.init(identity: changedStage.sourceIdentity, fromOffset: 0, nextOffset: 2, fromState: .start, nextState: .trailing, complete: true, records: mixedRecords))
try changedStage.inspectAttachments(from: mixedSource, to: mixedTarget, isAllowed: { true })
try Data("appeared".utf8).write(to: mixedSource.appendingPathComponent("absent.jpg"))
do {
    _ = try changedStage.prepareAttachments(from: mixedSource, to: mixedTarget, isAllowed: { true })
    throw TestFailure.failed
} catch LocalMessageRestoreStage.Failure.sourceChanged {}
try FileManager.default.removeItem(at: mixedSource.appendingPathComponent("absent.jpg"))
let deniedPath = mixedSource.appendingPathComponent("denied.jpg")
try Data("denied".utf8).write(to: deniedPath)
try check(chmod(deniedPath.path, 0) == 0)
let deniedStage = try LocalMessageRestoreStage(directory: mixedRoot, account: 1, source: syntheticFile)
_ = try deniedStage.append(.init(identity: deniedStage.sourceIdentity, fromOffset: 0, nextOffset: 2, fromState: .start, nextState: .trailing, complete: true, records: [.init(id: "denied", accountPeerId: 1, peerId: 7, messageId: 3, date: 3, text: "denied", mediaPath: "denied.jpg")]))
do {
    try deniedStage.inspectAttachments(from: mixedSource, to: mixedTarget, isAllowed: { true })
    throw TestFailure.failed
} catch LocalMessageRestoreStage.Failure.attachmentUnavailable {}
try check(chmod(deniedPath.path, S_IRUSR | S_IWUSR) == 0)
let symlinkStage = try LocalMessageRestoreStage(directory: mixedRoot, account: 1, source: syntheticFile)
_ = try symlinkStage.append(.init(identity: symlinkStage.sourceIdentity, fromOffset: 0, nextOffset: 2, fromState: .start, nextState: .trailing, complete: true, records: [mixedRecords[1]]))
try FileManager.default.createSymbolicLink(atPath: mixedSource.appendingPathComponent("absent.jpg").path, withDestinationPath: "nonexistent")
do {
    try symlinkStage.inspectAttachments(from: mixedSource, to: mixedTarget, isAllowed: { true })
    throw TestFailure.failed
} catch LocalMessageRestoreStage.Failure.attachmentUnavailable {}
try FileManager.default.removeItem(at: mixedSource.appendingPathComponent("absent.jpg"))
let restoreDirectory = directory.appendingPathComponent("restore")
try FileManager.default.createDirectory(at: restoreDirectory, withIntermediateDirectories: true)
let restoreSource = restoreDirectory.appendingPathComponent("input.json")
try Data("[{}]".utf8).write(to: restoreSource)
let restoreHandle = try FileHandle(forReadingFrom: restoreSource)
defer { restoreHandle.closeFile() }
let restoreDeleted = LocalDeletedMessagesJournal()
let restoreEdits = LocalEditHistoryJournal()
restoreDeleted.start(in: restoreDirectory)
restoreEdits.start(in: restoreDirectory)
restoreDeleted.append(.init(id: "old-deleted", accountPeerId: 1, peerId: 1, messageId: 1, date: 1, text: "old"))
restoreDeleted.append(.init(id: "other-deleted", accountPeerId: 2, peerId: 1, messageId: 1, date: 1, text: "other"))
restoreDeleted.append(.init(id: "hidden-deleted", accountPeerId: 1, peerId: 9, messageId: 1, date: 1, text: "hidden"))
restoreEdits.append(.init(id: "old-edit", accountPeerId: 1, peerId: 1, messageId: 1, date: 1, text: "before", kind: .edited))
restoreEdits.append(.init(id: "other-edit", accountPeerId: 2, peerId: 1, messageId: 1, date: 1, text: "other", kind: .edited))
try check(restoreDeleted.flush() && restoreEdits.flush())
let restoreStage = try LocalMessageRestoreStage(directory: restoreDirectory, account: 1, source: restoreHandle)
_ = try restoreStage.append(.init(identity: restoreStage.sourceIdentity, fromOffset: 0, nextOffset: 4, fromState: .start, nextState: .trailing, complete: true, records: [.init(id: "new-deleted", accountPeerId: 1, peerId: 1, messageId: 2, date: 2, text: "new"), .init(id: "new-edit", accountPeerId: 1, peerId: 1, messageId: 2, date: 2, text: "edit", kind: .edited)]))
_ = try restoreStage.prepareAttachments(from: nil, to: restoreDirectory, isAllowed: { true })
let oldCheckpoint = try restoreDeleted.restoreCheckpoint(account: 1, edits: restoreEdits)
restoreDeleted.append(.init(id: "concurrent", accountPeerId: 1, peerId: 1, messageId: 3, date: 3, text: "new arrival"))
try check(restoreDeleted.flush())
do {
    _ = try restoreDeleted.applyRestoreRetainingStage(stage: restoreStage, checkpoint: oldCheckpoint, mode: .replace, edits: restoreEdits, gate: LocalMessageRestoreAccessGate(), isPeerAllowed: { _ in true }, isAllowed: { true })
    throw TestFailure.failed
} catch LocalDeletedMessagesJournal.RestoreError.changed {}
try check(try restoreDeleted.records(account: 1, peer: 1).get().count == 2)
let restoreCheckpoint = try restoreDeleted.restoreCheckpoint(account: 1, edits: restoreEdits)
var accessChecks = 0
do {
    _ = try restoreDeleted.applyRestoreRetainingStage(stage: restoreStage, checkpoint: restoreCheckpoint, mode: .replace, edits: restoreEdits, gate: LocalMessageRestoreAccessGate(), isPeerAllowed: { _ in true }, isAllowed: {
        accessChecks += 1
        return accessChecks < 5
    })
    throw TestFailure.failed
} catch LocalDeletedMessagesJournal.RestoreError.accessChanged {}
try check(try restoreDeleted.records(account: 1, peer: 1).get().count == 2)
try check(restoreEdits.edits(account: 1, peer: 1, namespace: 0, message: 1).map(\.id) == ["old-edit"])
try check(!(try restoreDeleted.wasRestoreApplied(session: restoreStage.directory.lastPathComponent, account: 1).get()))
do {
    _ = try restoreDeleted.applyRestoreRetainingStage(stage: restoreStage, checkpoint: restoreCheckpoint, mode: .replace, edits: restoreEdits, gate: LocalMessageRestoreAccessGate(), isPeerAllowed: { _ in false }, isAllowed: { true })
    throw TestFailure.failed
} catch LocalDeletedMessagesJournal.RestoreError.accessChanged {}
try check(try restoreDeleted.records(account: 1, peer: 1).get().count == 2)
do {
    _ = try restoreDeleted.applyRestoreRetainingStage(stage: restoreStage, checkpoint: restoreCheckpoint, mode: .replace, edits: restoreEdits, gate: LocalMessageRestoreAccessGate(), isPeerAllowed: { $0 != 9 }, isAllowed: { true })
    throw TestFailure.failed
} catch LocalDeletedMessagesJournal.RestoreError.accessChanged {}
try check(try restoreDeleted.records(account: 1, peer: 9).get().map(\.id) == ["hidden-deleted"])
let outcome = try restoreDeleted.applyRestoreRetainingStage(stage: restoreStage, checkpoint: restoreCheckpoint, mode: .replace, edits: restoreEdits, gate: LocalMessageRestoreAccessGate(), isPeerAllowed: { _ in true }, isAllowed: { true })
try check(outcome == .applied)
try check(try restoreDeleted.records(account: 1, peer: 1).get().map(\.id) == ["new-deleted"])
try check(restoreEdits.edits(account: 1, peer: 1, namespace: 0, message: 1).isEmpty)
try check(restoreEdits.edits(account: 1, peer: 1, namespace: 0, message: 2).map(\.id) == ["new-edit"])
try check(try restoreDeleted.records(account: 2, peer: 1).get().map(\.id) == ["other-deleted"])
try check(restoreEdits.edits(account: 2, peer: 1, namespace: 0, message: 1).map(\.id) == ["other-edit"])
let duplicateOutcome = try restoreDeleted.applyRestoreRetainingStage(stage: restoreStage, checkpoint: restoreCheckpoint, mode: .replace, edits: restoreEdits, gate: LocalMessageRestoreAccessGate(), isPeerAllowed: { _ in true }, isAllowed: { true })
try check(duplicateOutcome == .alreadyApplied)
let restartedDeleted = LocalDeletedMessagesJournal()
restartedDeleted.start(in: restoreDirectory)
try check(restartedDeleted.flush())
try check(try restartedDeleted.wasRestoreApplied(session: restoreStage.directory.lastPathComponent, account: 1).get())
let conflictStage = try LocalMessageRestoreStage(directory: restoreDirectory, account: 1, source: restoreHandle)
_ = try conflictStage.append(.init(identity: conflictStage.sourceIdentity, fromOffset: 0, nextOffset: 4, fromState: .start, nextState: .trailing, complete: true, records: [.init(id: "new-deleted", accountPeerId: 1, peerId: 1, messageId: 2, date: 2, text: "conflicting")]))
_ = try conflictStage.prepareAttachments(from: nil, to: restoreDirectory, isAllowed: { true })
let conflictCheckpoint = try restoreDeleted.restoreCheckpoint(account: 1, edits: restoreEdits)
do {
    _ = try restoreDeleted.applyRestoreRetainingStage(stage: conflictStage, checkpoint: conflictCheckpoint, mode: .merge, edits: restoreEdits, gate: LocalMessageRestoreAccessGate(), isPeerAllowed: { _ in true }, isAllowed: { true })
    throw TestFailure.failed
} catch LocalDeletedMessagesJournal.RestoreError.invalidStage {}
try check(try restoreDeleted.records(account: 1, peer: 1).get().first?.text == "new")
try check(!(try restoreDeleted.wasRestoreApplied(session: conflictStage.directory.lastPathComponent, account: 1).get()))
let mergeStage = try LocalMessageRestoreStage(directory: restoreDirectory, account: 1, source: restoreHandle)
_ = try mergeStage.append(.init(identity: mergeStage.sourceIdentity, fromOffset: 0, nextOffset: 4, fromState: .start, nextState: .trailing, complete: true, records: [.init(id: "merge-deleted", accountPeerId: 1, peerId: 1, messageId: 4, date: 4, text: "merge"), .init(id: "merge-edit", accountPeerId: 1, peerId: 1, messageId: 4, date: 4, text: "merge", kind: .edited)]))
_ = try mergeStage.prepareAttachments(from: nil, to: restoreDirectory, isAllowed: { true })
let editCheckpoint = try restoreDeleted.restoreCheckpoint(account: 1, edits: restoreEdits)
restoreEdits.append(.init(id: "concurrent-edit", accountPeerId: 1, peerId: 1, messageId: 5, date: 5, text: "new", kind: .edited))
try check(restoreEdits.flush())
do {
    _ = try restoreDeleted.applyRestoreRetainingStage(stage: mergeStage, checkpoint: editCheckpoint, mode: .merge, edits: restoreEdits, gate: LocalMessageRestoreAccessGate(), isPeerAllowed: { _ in true }, isAllowed: { true })
    throw TestFailure.failed
} catch LocalDeletedMessagesJournal.RestoreError.changed {}
try check(try restoreDeleted.records(account: 1, peer: 1).get().map(\.id) == ["new-deleted"])
let legacyCheckpoint = try restoreDeleted.restoreCheckpoint(account: 1, edits: restoreEdits)
let editLegacyURL = restoreDirectory.appendingPathComponent("message-edit-history-v1.json")
try JSONEncoder().encode([MessageSavingRecord]()).write(to: editLegacyURL, options: .atomic)
do {
    _ = try restoreDeleted.applyRestoreRetainingStage(stage: mergeStage, checkpoint: legacyCheckpoint, mode: .merge, edits: restoreEdits, gate: LocalMessageRestoreAccessGate(), isPeerAllowed: { _ in true }, isAllowed: { true })
    throw TestFailure.failed
} catch LocalDeletedMessagesJournal.RestoreError.changed {}
try check(try restoreDeleted.records(account: 1, peer: 1).get().map(\.id) == ["new-deleted"])
try check(awaitLegacy(restoreEdits))
let mergeCheckpoint = try restoreDeleted.restoreCheckpoint(account: 1, edits: restoreEdits)
try check(try restoreDeleted.applyRestoreRetainingStage(stage: mergeStage, checkpoint: mergeCheckpoint, mode: .merge, edits: restoreEdits, gate: LocalMessageRestoreAccessGate(), isPeerAllowed: { _ in true }, isAllowed: { true }) == .applied)
try check(Set(try restoreDeleted.records(account: 1, peer: 1).get().map(\.id)) == Set(["new-deleted", "merge-deleted"]))
try check(restoreEdits.edits(account: 1, peer: 1, namespace: 0, message: 2).map(\.id) == ["new-edit"])
try check(restoreEdits.edits(account: 1, peer: 1, namespace: 0, message: 4).map(\.id) == ["merge-edit"])
let restoreMediaRoot = restoreDirectory.appendingPathComponent("source-media")
let restoreMediaTarget = restoreDirectory.appendingPathComponent("target-media")
try FileManager.default.createDirectory(at: restoreMediaRoot, withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: restoreMediaTarget, withIntermediateDirectories: true)
try Data("attachment".utf8).write(to: restoreMediaRoot.appendingPathComponent("photo.jpg"))
let duplicateMediaDeleted = MessageSavingRecord(id: "duplicate-media-deleted", accountPeerId: 1, peerId: 1, messageId: 201, date: 201, text: "old media", mediaPath: "/missing/old.jpg")
let duplicateMediaEdit = MessageSavingRecord(id: "duplicate-media-edit", accountPeerId: 1, peerId: 1, messageId: 202, date: 202, text: "old edit", kind: .edited)
restoreDeleted.append(duplicateMediaDeleted)
restoreEdits.append(duplicateMediaEdit)
try check(restoreDeleted.flush() && restoreEdits.flush())
for existing in [duplicateMediaDeleted, duplicateMediaEdit] {
    let duplicateStage = try LocalMessageRestoreStage(directory: restoreDirectory, account: 1, source: restoreHandle)
    _ = try duplicateStage.append(.init(identity: duplicateStage.sourceIdentity, fromOffset: 0, nextOffset: 4, fromState: .start, nextState: .trailing, complete: true, records: [existing.withMediaPath("photo.jpg")]))
    let duplicateCheckpoint = try restoreDeleted.restoreCheckpoint(account: 1, edits: restoreEdits)
    do {
        try restoreDeleted.preflightRestore(stage: duplicateStage, checkpoint: duplicateCheckpoint, mode: .merge, gate: LocalMessageRestoreAccessGate(), isPeerAllowed: { _ in true }, isAllowed: { true })
        throw TestFailure.failed
    } catch LocalDeletedMessagesJournal.RestoreError.invalidStage {}
    try check(try FileManager.default.contentsOfDirectory(atPath: restoreMediaTarget.path).isEmpty)
    _ = try duplicateStage.prepareAttachments(from: restoreMediaRoot, to: restoreMediaTarget, isAllowed: { true })
    do {
        _ = try restoreDeleted.applyRestore(stage: duplicateStage, checkpoint: duplicateCheckpoint, mode: .merge, edits: restoreEdits, targetDirectory: restoreMediaTarget, gate: LocalMessageRestoreAccessGate(), isPeerAllowed: { _ in true }, isAllowed: { true })
        throw TestFailure.failed
    } catch LocalDeletedMessagesJournal.RestoreError.invalidStage {}
    try check(try FileManager.default.contentsOfDirectory(atPath: restoreMediaTarget.path).isEmpty)
}
try check(try restoreDeleted.records(account: 1, peer: 1).get().first { $0.id == duplicateMediaDeleted.id }?.mediaPath == "/missing/old.jpg")
try check(restoreEdits.edits(account: 1, peer: 1, namespace: 0, message: 202).first?.mediaPath == nil)
let mediaStage = try LocalMessageRestoreStage(directory: restoreDirectory, account: 1, source: restoreHandle)
_ = try mediaStage.append(.init(identity: mediaStage.sourceIdentity, fromOffset: 0, nextOffset: 4, fromState: .start, nextState: .trailing, complete: true, records: [.init(id: "media-deleted", accountPeerId: 1, peerId: 1, messageId: 6, date: 6, text: "photo", mediaPath: "photo.jpg")]))
_ = try mediaStage.prepareAttachments(from: restoreMediaRoot, to: restoreMediaTarget, isAllowed: { true })
let mediaCheckpoint = try restoreDeleted.restoreCheckpoint(account: 1, edits: restoreEdits)
try check(try restoreDeleted.applyRestoreRetainingStage(stage: mediaStage, checkpoint: mediaCheckpoint, mode: .merge, edits: restoreEdits, gate: LocalMessageRestoreAccessGate(), isPeerAllowed: { _ in true }, isAllowed: { true }) == .applied)
let restoredMedia = try restoreDeleted.records(account: 1, peer: 1).get().first { $0.id == "media-deleted" }
try check(restoredMedia?.mediaPath != nil)
try check(try Data(contentsOf: URL(fileURLWithPath: restoredMedia!.mediaPath!)) == Data("attachment".utf8))
let racingStage = try LocalMessageRestoreStage(directory: restoreDirectory, account: 1, source: restoreHandle)
_ = try racingStage.append(.init(identity: racingStage.sourceIdentity, fromOffset: 0, nextOffset: 4, fromState: .start, nextState: .trailing, complete: true, records: [.init(id: "race-import", accountPeerId: 1, peerId: 1, messageId: 7, date: 7, text: "import")]))
_ = try racingStage.prepareAttachments(from: nil, to: restoreDirectory, isAllowed: { true })
let racingCheckpoint = try restoreDeleted.restoreCheckpoint(account: 1, edits: restoreEdits)
var racingChecks = 0
try check(try restoreDeleted.applyRestoreRetainingStage(stage: racingStage, checkpoint: racingCheckpoint, mode: .replace, edits: restoreEdits, gate: LocalMessageRestoreAccessGate(), isPeerAllowed: { _ in true }, isAllowed: {
    racingChecks += 1
    if racingChecks == 2 {
        restoreEdits.append(.init(id: "arrived-during-restore", accountPeerId: 1, peerId: 1, messageId: 8, date: 8, text: "concurrent", kind: .edited))
    }
    return true
}) == .applied)
try check(restoreEdits.flush())
try check(restoreEdits.edits(account: 1, peer: 1, namespace: 0, message: 8).map(\.id) == ["arrived-during-restore"])
let gateStage = try LocalMessageRestoreStage(directory: restoreDirectory, account: 1, source: restoreHandle)
_ = try gateStage.append(.init(identity: gateStage.sourceIdentity, fromOffset: 0, nextOffset: 4, fromState: .start, nextState: .trailing, complete: true, records: [.init(id: "gate-import", accountPeerId: 1, peerId: 1, messageId: 9, date: 9, text: "guarded")]))
_ = try gateStage.prepareAttachments(from: nil, to: restoreDirectory, isAllowed: { true })
let gateCheckpoint = try restoreDeleted.restoreCheckpoint(account: 1, edits: restoreEdits)
let mutationGate = LocalMessageRestoreAccessGate.acquire(ifAllowed: { true }, validate: { true })!
let staleSnapshot = LocalMessageRestoreAccessGate.acquire(ifAllowed: {
    LocalMessageRestoreAccessGate.withAccessMutation {}
    return true
}, validate: { true })
try check(staleSnapshot == nil)
LocalMessageRestoreAccessGate.withAccessMutation {}
do {
    try mutationGate.commit { throw TestFailure.failed }
    throw TestFailure.failed
} catch LocalDeletedMessagesJournal.RestoreError.accessChanged {}
let validationGate = LocalMessageRestoreAccessGate.acquire(ifAllowed: { true }, validate: { false })!
do {
    try validationGate.commit { throw TestFailure.failed }
    throw TestFailure.failed
} catch LocalDeletedMessagesJournal.RestoreError.accessChanged {}
let serialGate = LocalMessageRestoreAccessGate.acquire(ifAllowed: { true }, validate: { true })!
let startedMutation = DispatchSemaphore(value: 0)
let finishedMutation = DispatchSemaphore(value: 0)
try serialGate.commit {
    DispatchQueue.global().async {
        startedMutation.signal()
        LocalMessageRestoreAccessGate.withAccessMutation {}
        finishedMutation.signal()
    }
    try check(startedMutation.wait(timeout: .now() + 5) == .success)
    try check(finishedMutation.wait(timeout: .now() + 0.1) == .timedOut)
}
try check(finishedMutation.wait(timeout: .now() + 5) == .success && !serialGate.isValid)
let accessGate = LocalMessageRestoreAccessGate()
var gateChecks = 0
do {
    _ = try restoreDeleted.applyRestoreRetainingStage(stage: gateStage, checkpoint: gateCheckpoint, mode: .merge, edits: restoreEdits, gate: accessGate, isPeerAllowed: { _ in true }, isAllowed: {
        gateChecks += 1
        if gateChecks == 5 { accessGate.invalidate() }
        return true
    })
    throw TestFailure.failed
} catch LocalDeletedMessagesJournal.RestoreError.accessChanged {}
try check(gateChecks == 5)
try check(!(try restoreDeleted.wasRestoreApplied(session: gateStage.directory.lastPathComponent, account: 1).get()))
try check(!(try restoreDeleted.records(account: 1, peer: 1).get().contains { $0.id == "gate-import" }))
let missingTargetStage = try LocalMessageRestoreStage(directory: restoreDirectory, account: 1, source: restoreHandle)
_ = try missingTargetStage.append(.init(identity: missingTargetStage.sourceIdentity, fromOffset: 0, nextOffset: 4, fromState: .start, nextState: .trailing, complete: true, records: [.init(id: "lost-target", accountPeerId: 1, peerId: 1, messageId: 31, date: 31, text: "photo", mediaPath: "photo.jpg")]))
_ = try missingTargetStage.prepareAttachments(from: restoreMediaRoot, to: restoreMediaTarget, isAllowed: { true })
let missingTargetCheckpoint = try restoreDeleted.restoreCheckpoint(account: 1, edits: restoreEdits)
try check(try restoreDeleted.applyRestoreRetainingStage(stage: missingTargetStage, checkpoint: missingTargetCheckpoint, mode: .merge, edits: restoreEdits, gate: LocalMessageRestoreAccessGate(), isPeerAllowed: { _ in true }, isAllowed: { true }) == .applied)
let missingTargetRecord = try restoreDeleted.records(account: 1, peer: 1).get().first { $0.id == "lost-target" }!
try FileManager.default.removeItem(atPath: missingTargetRecord.mediaPath!)
try missingTargetStage.releaseForRecovery()
let missingTargetResult = try LocalMessageRestoreRecovery.recover(stageDirectory: missingTargetStage.directory, stagingRoot: restoreDirectory, targetDirectory: restoreMediaTarget, deleted: restoreDeleted)
try check(missingTargetResult == .conflict)
let preservedStageFiles = try FileManager.default.contentsOfDirectory(atPath: missingTargetStage.directory.path)
try check(preservedStageFiles.contains { $0.hasPrefix("attachment-") })
let autoFailStage = try LocalMessageRestoreStage(directory: restoreDirectory, account: 1, source: restoreHandle)
_ = try autoFailStage.append(.init(identity: autoFailStage.sourceIdentity, fromOffset: 0, nextOffset: 4, fromState: .start, nextState: .trailing, complete: true, records: [.init(id: "auto-fail", accountPeerId: 1, peerId: 1, messageId: 40, date: 40, text: "photo", mediaPath: "photo.jpg")]))
let beforeAutoFail = Set(try FileManager.default.contentsOfDirectory(atPath: restoreMediaTarget.path))
_ = try autoFailStage.prepareAttachments(from: restoreMediaRoot, to: restoreMediaTarget, isAllowed: { true })
let afterAutoFail = Set(try FileManager.default.contentsOfDirectory(atPath: restoreMediaTarget.path))
let automaticCopy = afterAutoFail.subtracting(beforeAutoFail).first!
let autoFailCheckpoint = try restoreDeleted.restoreCheckpoint(account: 1, edits: restoreEdits)
do {
    _ = try restoreDeleted.applyRestore(stage: autoFailStage, checkpoint: autoFailCheckpoint, mode: .merge, edits: restoreEdits, targetDirectory: restoreMediaTarget, gate: LocalMessageRestoreAccessGate(), isPeerAllowed: { _ in false }, isAllowed: { true })
    throw TestFailure.failed
} catch LocalDeletedMessagesJournal.RestoreError.accessChanged {}
try check(!FileManager.default.fileExists(atPath: autoFailStage.directory.path))
try check(!FileManager.default.fileExists(atPath: restoreMediaTarget.appendingPathComponent(automaticCopy).path))
let autoSuccessStage = try LocalMessageRestoreStage(directory: restoreDirectory, account: 1, source: restoreHandle)
_ = try autoSuccessStage.append(.init(identity: autoSuccessStage.sourceIdentity, fromOffset: 0, nextOffset: 4, fromState: .start, nextState: .trailing, complete: true, records: [.init(id: "auto-success", accountPeerId: 1, peerId: 1, messageId: 41, date: 41, text: "photo", mediaPath: "photo.jpg")]))
_ = try autoSuccessStage.prepareAttachments(from: restoreMediaRoot, to: restoreMediaTarget, isAllowed: { true })
let autoSuccessCheckpoint = try restoreDeleted.restoreCheckpoint(account: 1, edits: restoreEdits)
let autoSuccess = try restoreDeleted.applyRestore(stage: autoSuccessStage, checkpoint: autoSuccessCheckpoint, mode: .merge, edits: restoreEdits, targetDirectory: restoreMediaTarget, gate: LocalMessageRestoreAccessGate(), isPeerAllowed: { _ in true }, isAllowed: { true })
try check(autoSuccess == .applied && !FileManager.default.fileExists(atPath: autoSuccessStage.directory.path))
let autoRecord = try restoreDeleted.records(account: 1, peer: 1).get().first { $0.id == "auto-success" }!
try check(try Data(contentsOf: URL(fileURLWithPath: autoRecord.mediaPath!)) == Data("attachment".utf8))
let committedMediaPath = restoredMedia!.mediaPath!
try mediaStage.releaseForRecovery()
let recoveredCommitted = try LocalMessageRestoreRecovery.recover(stageDirectory: mediaStage.directory, stagingRoot: restoreDirectory, targetDirectory: restoreMediaTarget, deleted: restoreDeleted)
try check(recoveredCommitted == .committed)
try check(FileManager.default.fileExists(atPath: committedMediaPath))
try check(!FileManager.default.fileExists(atPath: mediaStage.directory.path))
let userFile = restoreMediaTarget.appendingPathComponent("user.txt")
try Data("user data".utf8).write(to: userFile)
let discardedStage = try LocalMessageRestoreStage(directory: restoreDirectory, account: 1, source: restoreHandle)
_ = try discardedStage.append(.init(identity: discardedStage.sourceIdentity, fromOffset: 0, nextOffset: 4, fromState: .start, nextState: .trailing, complete: true, records: [.init(id: "discard-photo", accountPeerId: 1, peerId: 1, messageId: 20, date: 20, text: "photo", mediaPath: "photo.jpg")]))
_ = try discardedStage.prepareAttachments(from: restoreMediaRoot, to: restoreMediaTarget, isAllowed: { true })
var discardDB: OpaquePointer?
try check(sqlite3_open(discardedStage.directory.appendingPathComponent("stage.sqlite3").path, &discardDB) == SQLITE_OK)
var discardedQuery: OpaquePointer?
try check(sqlite3_prepare_v2(discardDB, "select target_name from stage_attachments", -1, &discardedQuery, nil) == SQLITE_OK && sqlite3_step(discardedQuery) == SQLITE_ROW)
let discardedTarget = String(cString: sqlite3_column_text(discardedQuery, 0))
sqlite3_finalize(discardedQuery)
try check(sqlite3_exec(discardDB, "update stage_attachments set copied = 0", nil, nil, nil) == SQLITE_OK)
try check(sqlite3_close(discardDB) == SQLITE_OK)
let discardedURL = restoreMediaTarget.appendingPathComponent(discardedTarget)
try check(FileManager.default.fileExists(atPath: discardedURL.path))
do {
    _ = try LocalMessageRestoreRecovery.recover(stageDirectory: discardedStage.directory, stagingRoot: restoreDirectory, targetDirectory: restoreMediaTarget, deleted: restoreDeleted)
    throw TestFailure.failed
} catch LocalMessageRestoreStage.Failure.busy {}
try check(FileManager.default.fileExists(atPath: discardedURL.path))
try discardedStage.releaseForRecovery()
let discardedOutcome = try LocalMessageRestoreRecovery.recover(stageDirectory: discardedStage.directory, stagingRoot: restoreDirectory, targetDirectory: restoreMediaTarget, deleted: restoreDeleted)
try check(discardedOutcome == .discarded)
try check(!FileManager.default.fileExists(atPath: discardedURL.path) && !FileManager.default.fileExists(atPath: discardedStage.directory.path))
try check(try Data(contentsOf: userFile) == Data("user data".utf8))
let conflictRecoveryStage = try LocalMessageRestoreStage(directory: restoreDirectory, account: 1, source: restoreHandle)
_ = try conflictRecoveryStage.append(.init(identity: conflictRecoveryStage.sourceIdentity, fromOffset: 0, nextOffset: 4, fromState: .start, nextState: .trailing, complete: true, records: [.init(id: "conflict-photo", accountPeerId: 1, peerId: 1, messageId: 21, date: 21, text: "photo", mediaPath: "photo.jpg")]))
_ = try conflictRecoveryStage.prepareAttachments(from: restoreMediaRoot, to: restoreMediaTarget, isAllowed: { true })
var conflictDB: OpaquePointer?
try check(sqlite3_open(conflictRecoveryStage.directory.appendingPathComponent("stage.sqlite3").path, &conflictDB) == SQLITE_OK)
var conflictQuery: OpaquePointer?
try check(sqlite3_prepare_v2(conflictDB, "select target_name from stage_attachments", -1, &conflictQuery, nil) == SQLITE_OK && sqlite3_step(conflictQuery) == SQLITE_ROW)
let conflictTarget = String(cString: sqlite3_column_text(conflictQuery, 0))
sqlite3_finalize(conflictQuery)
try check(sqlite3_close(conflictDB) == SQLITE_OK)
let conflictURL = restoreMediaTarget.appendingPathComponent(conflictTarget)
try Data("user replacement".utf8).write(to: conflictURL, options: .atomic)
try conflictRecoveryStage.releaseForRecovery()
let conflictRecovery = try LocalMessageRestoreRecovery.recover(stageDirectory: conflictRecoveryStage.directory, stagingRoot: restoreDirectory, targetDirectory: restoreMediaTarget, deleted: restoreDeleted)
try check(conflictRecovery == .conflict)
try check(try Data(contentsOf: conflictURL) == Data("user replacement".utf8))
try check(FileManager.default.fileExists(atPath: conflictRecoveryStage.directory.path))
let growingMedia = restoreDirectory.appendingPathComponent("growing-media")
try FileManager.default.createDirectory(at: growingMedia, withIntermediateDirectories: true)
try Data("aaaa".utf8).write(to: growingMedia.appendingPathComponent("a.bin"))
try Data("bbbb".utf8).write(to: growingMedia.appendingPathComponent("b.bin"))
let growthStage = try LocalMessageRestoreStage(directory: restoreDirectory, account: 1, source: restoreHandle)
_ = try growthStage.append(.init(identity: growthStage.sourceIdentity, fromOffset: 0, nextOffset: 4, fromState: .start, nextState: .trailing, complete: true, records: [.init(id: "grow-a", accountPeerId: 1, peerId: 1, messageId: 22, date: 22, text: "a", mediaPath: "a.bin"), .init(id: "grow-b", accountPeerId: 1, peerId: 1, messageId: 23, date: 23, text: "b", mediaPath: "b.bin")]))
var growthChecks = 0
do {
    _ = try growthStage.prepareAttachments(from: growingMedia, to: restoreMediaTarget, limits: .init(maximumFileBytes: 10, maximumTotalBytes: 8, minimumFreeBytes: 0), isAllowed: {
        growthChecks += 1
        if growthChecks == 7 { try! Data("bbbbbb".utf8).write(to: growingMedia.appendingPathComponent("b.bin")) }
        return true
    })
    throw TestFailure.failed
} catch LocalMessageRestoreStage.Failure.capacity {}
try check(!growthStage.attachmentsReady)
try growthStage.releaseForRecovery()
let growthCleanup = try LocalMessageRestoreRecovery.recover(stageDirectory: growthStage.directory, stagingRoot: restoreDirectory, targetDirectory: restoreMediaTarget, deleted: restoreDeleted)
try check(growthCleanup == .discarded)
try FileManager.default.removeItem(at: restoreSource)
try gateStage.releaseForRecovery()
let recoveredWithoutSource = try LocalMessageRestoreRecovery.recover(stageDirectory: gateStage.directory, stagingRoot: restoreDirectory, targetDirectory: restoreMediaTarget, deleted: restoreDeleted)
try check(recoveredWithoutSource == .discarded)
try check(!FileManager.default.fileExists(atPath: gateStage.directory.path))
let scanRoot = directory.appendingPathComponent("recovery-scan")
try FileManager.default.createDirectory(at: scanRoot, withIntermediateDirectories: true)
let scanInput = scanRoot.appendingPathComponent("input.json")
try Data("[{}]".utf8).write(to: scanInput)
let scanHandle = try FileHandle(forReadingFrom: scanInput)
defer { scanHandle.closeFile() }
let scanJournal = LocalDeletedMessagesJournal()
scanJournal.start(in: scanRoot)
try check(scanJournal.flush())
let activeStage = try LocalMessageRestoreStage(directory: scanRoot, account: 1, source: scanHandle)
let activeScan = LocalMessageRestoreRecovery.recoverAll(stagingRoot: scanRoot, targetDirectory: scanRoot, deleted: scanJournal)
try check(activeScan.busy == 1 && FileManager.default.fileExists(atPath: activeStage.directory.path))
try activeStage.releaseForRecovery()
let abandonedScan = LocalMessageRestoreRecovery.recoverAll(stagingRoot: scanRoot, targetDirectory: scanRoot, deleted: scanJournal)
try check(abandonedScan.discarded == 1 && !FileManager.default.fileExists(atPath: activeStage.directory.path))
let emptyStage = scanRoot.appendingPathComponent("message-restore-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: emptyStage, withIntermediateDirectories: false)
let emptyScan = LocalMessageRestoreRecovery.recoverAll(stagingRoot: scanRoot, targetDirectory: scanRoot, deleted: scanJournal)
try check(emptyScan.discarded == 1 && !FileManager.default.fileExists(atPath: emptyStage.path))
print("local deleted store synthetic tests passed")
