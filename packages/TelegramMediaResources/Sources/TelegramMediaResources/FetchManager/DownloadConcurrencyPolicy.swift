import Foundation

struct DownloadCandidate<Id: Hashable> {
    let id: Id
    let datacenterId: Int
    let size: Int64?
    let userInitiated: Bool
}

enum DownloadConcurrencyPolicy {
    private enum QueueKey: Hashable {
        case prefetch
        case user(datacenterId: Int, large: Bool)

        init<Id: Hashable>(_ candidate: DownloadCandidate<Id>) {
            if candidate.userInitiated {
                self = .user(datacenterId: candidate.datacenterId, large: candidate.size.map { $0 > 20 * 1024 * 1024 } ?? true)
            } else {
                self = .prefetch
            }
        }

        var limit: Int {
            switch self {
            case .prefetch: return 1
            case .user(_, let large): return large ? 2 : 5
            }
        }
    }

    static func additionalIds<Id: Hashable>(candidates: [DownloadCandidate<Id>], active: [DownloadCandidate<Id>]) -> [Id] {
        var counts: [QueueKey: Int] = [:]
        var activeIds = Set<Id>()
        for candidate in active where activeIds.insert(candidate.id).inserted {
            counts[QueueKey(candidate), default: 0] += 1
        }
        var selected: [Id] = []
        var seen = activeIds
        for candidate in candidates where seen.insert(candidate.id).inserted {
            let key = QueueKey(candidate)
            if counts[key, default: 0] < key.limit {
                counts[key, default: 0] += 1
                selected.append(candidate.id)
            }
        }
        return selected
    }
}

struct SerialDownloadDrain {
    private(set) var isDraining = false

    mutating func modeChanged(from wasParallel: Bool, to isParallel: Bool) {
        if isParallel {
            self.isDraining = false
        } else if wasParallel {
            self.isDraining = true
        }
    }

    mutating func mayActivate(topIsActive: Bool, activeCount: Int) -> Bool {
        if activeCount == 0 {
            self.isDraining = false
        }
        return !self.isDraining || topIsActive
    }
}
