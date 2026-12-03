import XCTest
@testable import AudioPlayerCore

final class PlaybackEndPolicyTests: XCTestCase {
    func testEachSettingStopsOnlyItsOwnVoicePlaylistItem() {
        XCTAssertTrue(shouldStopAfterPlayback(isVoicePlayer: true, kind: .voice, stopAfterVoice: true, stopAfterRoundVideo: false))
        XCTAssertFalse(shouldStopAfterPlayback(isVoicePlayer: true, kind: .voice, stopAfterVoice: false, stopAfterRoundVideo: true))
        XCTAssertTrue(shouldStopAfterPlayback(isVoicePlayer: true, kind: .roundVideo, stopAfterVoice: false, stopAfterRoundVideo: true))
        XCTAssertFalse(shouldStopAfterPlayback(isVoicePlayer: true, kind: .roundVideo, stopAfterVoice: true, stopAfterRoundVideo: false))
    }

    func testMusicAndUnclassifiedItemsKeepTheirExistingEndBehavior() {
        XCTAssertFalse(shouldStopAfterPlayback(isVoicePlayer: false, kind: .voice, stopAfterVoice: true, stopAfterRoundVideo: true))
        XCTAssertFalse(shouldStopAfterPlayback(isVoicePlayer: true, kind: .other, stopAfterVoice: true, stopAfterRoundVideo: true))
    }
}
