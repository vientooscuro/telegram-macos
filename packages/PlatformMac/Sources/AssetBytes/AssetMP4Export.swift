import AVFoundation
import Foundation

public extension AssetFile {
    func exportMP4(audio: AssetFile, to output: URL, cancelled: () -> Bool) -> Bool {
        guard let exporter = Self.prepare(video: urlAsset, audio: audio.urlAsset, output: output), !cancelled() else { return false }
        let done = DispatchSemaphore(value: 0)
        let deadline = ProcessInfo.processInfo.systemUptime + 60
        exporter.exportAsynchronously { done.signal() }
        while done.wait(timeout: .now() + .milliseconds(250)) == .timedOut {
            if cancelled() || ProcessInfo.processInfo.systemUptime >= deadline {
                exporter.cancelExport()
                return false
            }
        }
        return exporter.status == .completed && !cancelled()
    }

    private static func prepare(video: AVURLAsset, audio: AVURLAsset, output: URL) -> AVAssetExportSession? {
        guard !video.hasProtectedContent, !audio.hasProtectedContent,
              let sourceVideo = video.tracks(withMediaType: .video).first, let sourceAudio = audio.tracks(withMediaType: .audio).first,
              AssetMetadata.codec(sourceVideo) == kCMVideoCodecType_H264,
              AssetMetadata.codec(sourceAudio) == kAudioFormatMPEG4AAC,
              video.duration.seconds.isFinite, (0...180).contains(video.duration.seconds),
              sourceVideo.timeRange.duration.seconds > 0, sourceAudio.timeRange.duration.seconds > 0 else { return nil }

        let composition = AVMutableComposition()
        guard let videoTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let audioTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }
        let duration = CMTimeMinimum(video.duration, sourceVideo.timeRange.duration)
        do {
            try videoTrack.insertTimeRange(CMTimeRange(start: sourceVideo.timeRange.start, duration: duration), of: sourceVideo, at: .zero)
            let audioDuration = CMTimeMinimum(duration, sourceAudio.timeRange.duration)
            try audioTrack.insertTimeRange(CMTimeRange(start: sourceAudio.timeRange.start, duration: audioDuration), of: sourceAudio, at: .zero)
        } catch {
            return nil
        }
        videoTrack.preferredTransform = sourceVideo.preferredTransform
        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough),
              exporter.supportedFileTypes.contains(.mp4) else { return nil }
        exporter.outputURL = output
        exporter.outputFileType = .mp4
        exporter.shouldOptimizeForNetworkUse = true
        return exporter
    }
}
