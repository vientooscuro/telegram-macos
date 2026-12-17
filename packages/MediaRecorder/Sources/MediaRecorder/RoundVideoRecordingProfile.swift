import Foundation

struct RoundVideoRecordingProfile: Equatable {
    let frameRate: Int32
    let outputSide: Int
    let videoBitrateKbps: Int32
    let audioBitrateKbps: Int32

    init(recordAt60FPS: Bool, maximumQuality: Bool, limitToVga: Bool) {
        frameRate = recordAt60FPS ? 60 : 30
        outputSide = maximumQuality && !limitToVga ? 640 : 480
        videoBitrateKbps = maximumQuality ? (recordAt60FPS ? 7500 : 5000) : (recordAt60FPS ? 1500 : 1200)
        audioBitrateKbps = maximumQuality ? 128 : 64
    }
}
