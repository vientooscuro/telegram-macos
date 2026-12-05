import Foundation

final class ArchiveAutomaticRestoreScheduler {
    private let limit: Int
    private var active: Set<UUID> = []
    private var pending: [(UUID, () -> Void)] = []

    init(limit: Int) {
        precondition(limit > 0)
        self.limit = limit
    }

    var activeCount: Int { active.count }
    var pendingCount: Int { pending.count }

    func enqueue(_ id: UUID, start: @escaping () -> Void) {
        precondition(Thread.isMainThread)
        guard !active.contains(id), !pending.contains(where: { $0.0 == id }) else { return }
        pending.append((id, start))
        startPending()
    }

    func cancel(_ id: UUID) {
        precondition(Thread.isMainThread)
        pending.removeAll { $0.0 == id }
    }

    func finish(_ id: UUID) {
        precondition(Thread.isMainThread)
        pending.removeAll { $0.0 == id }
        guard active.remove(id) != nil else { return }
        startPending()
    }

    private func startPending() {
        while active.count < limit, !pending.isEmpty {
            let (id, start) = pending.removeFirst()
            active.insert(id)
            start()
        }
    }
}

struct ArchiveAutomaticRestoreState {
    private(set) var owners = 0
    private(set) var needsScan = false
    private var manual = false
    private var rescanAfterResume = false

    mutating func attach() -> Bool {
        owners += 1
        guard owners == 1 else { return false }
        needsScan = true
        return true
    }

    mutating func detach() -> Bool {
        guard owners > 0 else { return false }
        owners -= 1
        return owners == 0
    }

    mutating func started(resuming: Bool) {
        needsScan = false
        rescanAfterResume = resuming
    }
    mutating func blocked() {
        needsScan = owners > 0
        rescanAfterResume = false
    }
    mutating func manualTakeover() {
        manual = true
        needsScan = false
    }
    mutating func screenObservesRun() {
        manualTakeover()
    }
    mutating func finished() {
        manual = false
        rescanAfterResume = false
    }

    mutating func cancelled() {
        finished()
        needsScan = false
    }

    mutating func completed() -> Bool {
        manual = false
        let rescan = rescanAfterResume && owners > 0
        rescanAfterResume = false
        if rescan { needsScan = true }
        return rescan
    }
    var shouldCancelRunOnDetach: Bool { !manual }
}

struct ArchiveLocalRevisionState {
    private var previous: Int?

    mutating func shouldRestore(revision: Int, accessChanged: Bool) -> Bool {
        guard accessChanged || previous != revision else { return false }
        previous = revision
        return true
    }

    mutating func reset() { previous = nil }
}
