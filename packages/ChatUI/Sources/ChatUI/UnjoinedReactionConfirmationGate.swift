import Foundation

final class UnjoinedReactionConfirmationGate {
    static func requiresConfirmation(enabled: Bool, isUnjoinedChannel: Bool, isRemoving: Bool, isStars: Bool) -> Bool {
        enabled && isUnjoinedChannel && !isRemoving && !isStars
    }

    enum Allowed<Reaction: Hashable> {
        case all
        case limited(Set<Reaction>)
        case empty
    }

    static func permits<Reaction: Hashable>(_ reaction: Reaction, existing: Set<Reaction>, maximum: Int, isBroadcast: Bool, available: Set<Reaction>, allowed: Allowed<Reaction>) -> Bool {
        if existing.contains(reaction) { return true }
        guard existing.count < maximum else { return false }
        switch allowed {
        case .all:
            return !isBroadcast || available.contains(reaction)
        case let .limited(values):
            return values.contains(reaction)
        case .empty:
            return false
        }
    }

    static func perform(requiresConfirmation: Bool, isCurrent: @escaping () -> Bool, present: (@escaping () -> Void) -> Void, send: @escaping () -> Void) {
        guard requiresConfirmation else {
            send()
            return
        }
        var completed = false
        present {
            guard !completed else { return }
            completed = true
            guard isCurrent() else { return }
            send()
        }
    }
}
