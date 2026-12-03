import Foundation

struct MemberMessageSearchState: Equatable {
    struct Row: Equatable {
        let key: String
        let group: String
        let timestamp: Int32
        let messageId: Int32
        let text: String
    }

    private(set) var messages: [Row] = []
    private(set) var groupCount: Int?
    private(set) var searched = 0
    private(set) var finished = false
    private(set) var floodWait = false

    mutating func setGroups(_ count: Int) {
        groupCount = count
        if count == 0 { finished = true }
    }

    mutating func append(_ rows: [Row]) {
        guard !finished else { return }
        messages.append(contentsOf: rows)
        messages.sort { lhs, rhs in
            lhs.timestamp == rhs.timestamp ? lhs.messageId > rhs.messageId : lhs.timestamp > rhs.timestamp
        }
        searched += 1
        if let groupCount, searched >= groupCount { finished = true }
    }

    mutating func stopOnFloodWait() {
        finished = true
        floodWait = true
    }
}
