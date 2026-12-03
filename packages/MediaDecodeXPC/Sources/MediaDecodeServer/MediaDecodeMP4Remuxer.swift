import AVFoundation
import Darwin
import Foundation
import IOSurface
import MediaDecodeXPC

enum MediaDecodeMP4Remuxer {
    private static let maximumFileBytes: Int64 = 200 * 1024 * 1024

    static func remux(video: FileHandle, audio: FileHandle, output: FileHandle, board: IOSurface, slot: Int32, cancelled: () -> Bool) -> Bool {
        guard !cancelled(), let marker = MediaDecodeLimits.marker(board, slot: slot),
              let videoSize = regularFileSize(video), (1...maximumFileBytes).contains(videoSize),
              let audioSize = regularFileSize(audio), (1...maximumFileBytes).contains(audioSize),
              regularFileSize(output) == 0,
              let videoInput = MediaDecodeThumbnailInput(file: video),
              let audioInput = MediaDecodeThumbnailInput(file: audio) else { return false }

        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("media-mux-" + UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: scratch) }
        return withExtendedLifetime((videoInput, audioInput, board)) {
            guard let exporter = MediaDecodeWatchdog.shared.guarded(marker: marker, {
                prepare(video: videoInput.asset(fileExtension: "mp4"), audio: audioInput.asset(fileExtension: "m4a"), output: scratch)
            }), !cancelled() else { return false }
            let done = DispatchSemaphore(value: 0)
            let deadline = ProcessInfo.processInfo.systemUptime + 60
            exporter.exportAsynchronously { done.signal() }
            while done.wait(timeout: .now() + .milliseconds(250)) == .timedOut {
                if cancelled() || ProcessInfo.processInfo.systemUptime >= deadline {
                    exporter.cancelExport()
                    return false
                }
            }
            guard exporter.status == .completed, !cancelled(),
                  let file = try? FileHandle(forReadingFrom: scratch),
                  let size = regularFileSize(file), (1...maximumFileBytes).contains(size) else { return false }
            let copied = copy(file, to: output, bytes: size, cancelled: cancelled)
            if !copied {
                _ = ftruncate(output.fileDescriptor, 0)
            }
            return copied
        }
    }

    private static func prepare(video: AVURLAsset, audio: AVURLAsset, output: URL) -> AVAssetExportSession? {
        guard !video.hasProtectedContent, !audio.hasProtectedContent,
              let sourceVideo = video.tracks(withMediaType: .video).first, let sourceAudio = audio.tracks(withMediaType: .audio).first,
              let videoCodec = codec(sourceVideo), videoCodec == kCMVideoCodecType_H264,
              let audioCodec = codec(sourceAudio), audioCodec == kAudioFormatMPEG4AAC,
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

    private static func codec(_ track: AVAssetTrack) -> FourCharCode? {
        guard let description = track.formatDescriptions.first else { return nil }
        let value = description as AnyObject
        guard CFGetTypeID(value) == CMFormatDescriptionGetTypeID() else { return nil }
        return CMFormatDescriptionGetMediaSubType(value as! CMFormatDescription)
    }

    private static func regularFileSize(_ file: FileHandle) -> Int64? {
        var info = stat()
        guard fstat(file.fileDescriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        return info.st_size
    }

    private static func copy(_ source: FileHandle, to output: FileHandle, bytes: Int64, cancelled: () -> Bool) -> Bool {
        var buffer = Data(count: 256 * 1024)
        var offset: Int64 = 0
        while offset < bytes {
            if cancelled() { return false }
            let count = Int(min(Int64(buffer.count), bytes - offset))
            let length = buffer.withUnsafeMutableBytes { pread(source.fileDescriptor, $0.baseAddress, count, offset) }
            guard length > 0 else { return false }
            var copied = 0
            while copied < length {
                let written = buffer.withUnsafeBytes { data in
                    pwrite(output.fileDescriptor, data.baseAddress?.advanced(by: copied), length - copied, offset + Int64(copied))
                }
                guard written > 0 else { return false }
                copied += written
            }
            offset += Int64(length)
        }
        return !cancelled()
    }
}
