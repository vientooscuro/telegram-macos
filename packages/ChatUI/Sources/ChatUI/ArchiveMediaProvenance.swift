import Foundation

struct ArchiveMediaProvenance: Equatable {
    let source: String
    let generation: Int64
    let revision: String

    enum Decision: Equatable {
        case skip
        case attach
        case refresh
        case replace
        case conflict
    }

    static func decision(isArchived: Bool, hasMedia: Bool, current: Self?, incoming: Self?) -> Decision {
        guard isArchived else { return .skip }
        guard hasMedia else { return .attach }
        guard let current, let incoming, current.source == incoming.source else { return .conflict }
        if current == incoming { return .refresh }
        return incoming.generation > current.generation ? .replace : .skip
    }
}
