import Foundation

struct RoundVideoRecordingCountdown {
    private var deadline: TimeInterval?

    mutating func start(at timestamp: TimeInterval) {
        deadline = timestamp + 3
    }

    mutating func cancel() {
        deadline = nil
    }

    func remaining(at timestamp: TimeInterval) -> Int? {
        guard let deadline else { return nil }
        return max(0, min(3, Int(ceil(deadline - timestamp))))
    }
}
