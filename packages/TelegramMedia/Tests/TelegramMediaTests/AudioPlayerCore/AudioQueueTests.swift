import Foundation
import Postbox
@testable import TelegramMedia
import XCTest

final class AudioQueueTests: XCTestCase {
    private func shuffled(_ count: Int) -> APPlayback {
        var queue = APPlayback(kind: .music, rate: 1, volume: 1)
        let subscription = UUID()
        _ = queue.reduce(.start, from: nil, request: subscription, choice: 0)
        _ = queue.reduce(.order(.random), from: nil, request: UUID(), choice: 0)
        let tracks = (0 ..< count).map { APPlayback.Track(id: .id(AnyHashable($0)), resource: MediaResourceId("\($0)")) }
        _ = queue.reduce(.playlist(tracks, preferred: 0, updated: false), from: subscription, request: UUID(), choice: 0)
        return queue
    }

    private func finishSong(_ queue: inout APPlayback) -> Bool {
        for effect in queue.reduce(.ended, from: nil, request: UUID(), choice: 0) ?? [] {
            if case let .advance(index) = effect { _ = queue.reduce(.select(index), from: nil, request: UUID(), choice: 0) }
            if case .finish = effect { return true }
        }
        return false
    }

    func testProfileSelectionCanWaitForExplicitPlayback() throws {
        var queue = APPlayback(kind: .profile, rate: 1, volume: 1, autoplay: false)
        let subscription = UUID(), play = UUID()
        _ = queue.reduce(.start, from: nil, request: subscription, choice: 0)
        let tracks = [APPlayback.Track(id: .id(1), resource: MediaResourceId("music"))]
        let loaded = try XCTUnwrap(queue.reduce(.playlist(tracks, preferred: 0, updated: false), from: subscription, request: UUID(), choice: 0))
        XCTAssertEqual(queue.state.status, .paused)
        XCTAssertFalse(loaded.contains { if case .authorize = $0 { return true }; return false })
        _ = queue.reduce(.play, from: nil, request: play, choice: 0)
        let authorized = try XCTUnwrap(queue.reduce(.authorized(play, true, nil), from: play, request: UUID(), choice: 0))
        guard case .open = authorized.first else { return XCTFail("First play must open the selected track") }
    }

    func testShuffleEndsAfterEverySongWasPlayedOnce() {
        var queue = shuffled(4), heard: [Int?] = [queue.current]
        while !finishSong(&queue), heard.count < 10 { heard.append(queue.current) }
        XCTAssertEqual(heard, [0, 1, 2, 3])
    }

    func testReplayingASongDoesNotEndTheShuffleEarly() {
        for replays in 1 ... 3 {
            var queue = shuffled(4)
            XCTAssertFalse(finishSong(&queue))
            for _ in 0 ..< replays {
                _ = queue.reduce(.select(0), from: nil, request: UUID(), choice: 0)
                XCTAssertFalse(finishSong(&queue))
            }
            var heard: Set<Int?> = [0, queue.current]
            for _ in 0 ..< 10 where !finishSong(&queue) { heard.insert(queue.current) }
            XCTAssertEqual(heard, [0, 1, 2, 3])
        }
    }
}
