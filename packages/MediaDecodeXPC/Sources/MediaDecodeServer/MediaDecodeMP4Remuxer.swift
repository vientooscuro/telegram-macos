import AssetBytes
import Foundation
import MediaDecodeXPC
import PlatformServices

enum MediaDecodeMP4Remuxer {
    static func remux(video: FileHandle, audio: FileHandle, output: FileHandle, cancelled: () -> Bool) -> Bool {
        let files = Platform.current.regularFiles, limit = MediaDecodeDownloadedTracks.maximumFileBytes
        var info = stat()
        guard !cancelled(), files.readOnlySize(video, maximumBytes: limit) != nil, files.readOnlySize(audio, maximumBytes: limit) != nil,
              fstat(output.fileDescriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size == 0,
              fcntl(output.fileDescriptor, F_GETFL) & O_ACCMODE == O_WRONLY,
              let videoInput = MediaDecodeThumbnailInput(file: video), let audioInput = MediaDecodeThumbnailInput(file: audio) else { return false }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("media-mux-" + UUID().uuidString + ".mp4")
        defer { PlatformFiles.remove(scratch) }
        return withExtendedLifetime((videoInput, audioInput)) {
            guard videoInput.asset(fileExtension: "mp4").exportMP4(audio: audioInput.asset(fileExtension: "m4a"), to: scratch, cancelled: cancelled),
                  let file = files.openReadOnlyWithIdentity(scratch.path, maximumBytes: limit), file.size > 0 else { return false }
            var buffer = [UInt8](repeating: 0, count: 256 << 10)
            var offset: Int64 = 0
            while offset < file.size {
                let count = min(buffer.count, Int(file.size - offset))
                guard !cancelled(), let length = files.readChunk(file.handle, at: offset, count: count, into: &buffer), length > 0,
                      pwrite(output.fileDescriptor, buffer, length, offset) == length else { return false }
                offset += Int64(length)
            }
            return !cancelled()
        }
    }
}
