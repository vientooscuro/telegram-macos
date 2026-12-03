import SwiftSignalKit

final class RecentChatRecordSequencer {
    typealias Operation = (@escaping () -> Void) -> Void

    private struct Entry {
        let id: UInt64
        var resolved = false
        var operation: Operation?
    }

    private struct AccountQueue {
        var nextId: UInt64 = 0
        var running = false
        var entries: [Entry] = []
    }

    private let queues = Atomic<[Int64: AccountQueue]>(value: [:])

    func begin(accountId: Int64) -> UInt64 {
        var id: UInt64 = 0
        _ = queues.modify { current in
            var updated = current
            var queue = updated[accountId] ?? AccountQueue()
            queue.nextId &+= 1
            id = queue.nextId
            queue.entries.append(Entry(id: id))
            updated[accountId] = queue
            return updated
        }
        return id
    }

    func resolve(accountId: Int64, id: UInt64, operation: Operation?) {
        _ = queues.modify { current in
            var updated = current
            guard var queue = updated[accountId], let index = queue.entries.firstIndex(where: { $0.id == id }), !queue.entries[index].resolved else { return current }
            queue.entries[index].resolved = true
            queue.entries[index].operation = operation
            updated[accountId] = queue
            return updated
        }
        drain(accountId: accountId)
    }

    private func drain(accountId: Int64) {
        var operation: Operation?
        _ = queues.modify { current in
            var updated = current
            guard var queue = updated[accountId], !queue.running else { return current }
            while let first = queue.entries.first, first.resolved {
                queue.entries.removeFirst()
                if let next = first.operation {
                    queue.running = true
                    operation = next
                    break
                }
            }
            updated[accountId] = queue
            return updated
        }
        operation? { [weak self] in
            guard let self else { return }
            _ = self.queues.modify { current in
                var updated = current
                guard var queue = updated[accountId] else { return current }
                queue.running = false
                updated[accountId] = queue
                return updated
            }
            self.drain(accountId: accountId)
        }
    }
}
