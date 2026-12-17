import Foundation
import CoreGraphics
import ImageIO
import ImageDecodeXPC
import MediaDecodeXPC
import Postbox
import SwiftSignalKit
import TelegramCore

public final class StickerImageExport {
    public static let maximumSourceBytes: Int64 = 32 * 1024 * 1024
    private static let maximumFrames = 1200
    private static let maximumSide = 512
    private static let queue = DispatchQueue(label: "org.telegram.sticker-export", qos: .userInitiated)

    public let url: URL
    public let uniformTypeIdentifier: String

    private init(animated: Bool) {
        let extensionName = animated ? "gif" : "png"
        url = FileManager.default.temporaryDirectory.appendingPathComponent("Sticker-\(UUID().uuidString).\(extensionName)")
        uniformTypeIdentifier = animated ? "com.compuserve.gif" : "public.png"
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    public static func create(from resource: MediaResourceData, file: TelegramMediaFile) -> Signal<StickerImageExport?, NoError> {
        return Signal { subscriber in
            let cancelled = Atomic(value: false)
            queue.async {
                let isCancelled = { cancelled.with { $0 } }
                guard !isCancelled() else { return }
                let export = encode(resource: resource, file: file, isCancelled: isCancelled)
                guard !isCancelled() else { return }
                subscriber.putNext(export)
                subscriber.putCompletion()
            }
            return ActionDisposable { _ = cancelled.swap(true) }
        }
    }

    private static func encode(resource: MediaResourceData, file: TelegramMediaFile, isCancelled: @escaping () -> Bool) -> StickerImageExport? {
        guard file.isSticker, resource.complete, let reader = resource.reader(),
              (1 ... maximumSourceBytes).contains(reader.contentSize), !isCancelled() else { return nil }

        let output = StickerImageExport(animated: file.isAnimatedSticker || file.isVideoSticker)
        let width = Int(file.dimensions?.width ?? Int32(maximumSide))
        let height = Int(file.dimensions?.height ?? Int32(maximumSide))
        let size = fittedSize(width: width, height: height)
        let success: Bool
        if file.isVideoSticker {
            if let signature = MediaBoxContent.read(path: resource.storagePath, offset: 0, count: 12),
               signature.starts(with: [0x52, 0x49, 0x46, 0x46]), signature.dropFirst(8).elementsEqual([0x57, 0x45, 0x42, 0x50]),
               let data = reader.readAll(), Int64(data.count) <= maximumSourceBytes,
               let source = decodeWebP(data, isCancelled: isCancelled) {
                success = writeGIF(output: output, frameCount: 1, frameRate: 1, isCancelled: isCancelled) { _ in
                    scaleImage(source, size: size)
                }
            } else {
                success = writeWebM(path: resource.storagePath, size: size, output: output, isCancelled: isCancelled)
            }
        } else if let data = reader.readAll(), Int64(data.count) <= maximumSourceBytes, !isCancelled() {
            if file.isAnimatedSticker {
                success = writeLottie(data: data, size: size, output: output, isCancelled: isCancelled)
            } else {
                success = writePNG(data: data, output: output, isCancelled: isCancelled)
            }
        } else {
            success = false
        }
        return success && !isCancelled() ? output : nil
    }

    private static func fittedSize(width: Int, height: Int) -> (width: Int, height: Int) {
        guard width > 0, height > 0 else { return (maximumSide, maximumSide) }
        let scale = Double(maximumSide) / Double(max(width, height))
        return (max(1, Int(Double(width) * scale)), max(1, Int(Double(height) * scale)))
    }

    private static func decodeWebP(_ data: Data, isCancelled: @escaping () -> Bool) -> CGImage? {
        var webp = ImageDecodeOptions()
        webp.format = .webP
        return ImageDecodeClient.shared.decodeSynchronously(data, options: webp, isCancelled: isCancelled)?.image
    }

    private static func writePNG(data: Data, output: StickerImageExport, isCancelled: @escaping () -> Bool) -> Bool {
        let image = decodeWebP(data, isCancelled: isCancelled)
            ?? ImageDecodeClient.shared.decodeSynchronously(data, isCancelled: isCancelled)?.image
        guard !isCancelled(), let image,
              let destination = CGImageDestinationCreateWithURL(output.url as CFURL, output.uniformTypeIdentifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination)
    }

    private static func writeLottie(data: Data, size: (width: Int, height: Int), output: StickerImageExport, isCancelled: () -> Bool) -> Bool {
        guard let renderer = makeLottieRenderer?(data, nil, nil) else { return false }
        let start = renderer.startFrame()
        let frameCount = Int(renderer.endFrame()) - Int(start)
        let bytesPerRow = (size.width * 4 + 63) & ~63
        return writeGIF(output: output, frameCount: frameCount, frameRate: Double(renderer.fps()), isCancelled: isCancelled) { index in
            var pixels = Data(count: bytesPerRow * size.height)
            let rendered = pixels.withUnsafeMutableBytes { bytes in
                guard let pixels = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
                return renderer.renderFrameWaiting(with: start + Int32(index), into: pixels, width: Int32(size.width),
                                                   height: Int32(size.height), bytesPerRow: Int32(bytesPerRow), timeout: 2)
            }
            return rendered ? image(pixels: pixels, size: size, bytesPerRow: bytesPerRow) : nil
        }
    }

    private static func writeWebM(path: String, size: (width: Int, height: Int), output: StickerImageExport, isCancelled: @escaping () -> Bool) -> Bool {
        guard let count = countVideoFrames(path: path, isCancelled: isCancelled),
              let stream = openVideo(path: path, isCancelled: isCancelled) else { return false }
        defer { stream.close() }
        let bytesPerRow = size.width * 4
        let frameRate = min(30, stream.info.frameRate.rounded(.towardZero))
        return writeGIF(output: output, frameCount: count, frameRate: frameRate, isCancelled: isCancelled) { _ in
            guard case let .success(.video(frame))? = readVideo(stream, isCancelled: isCancelled),
                  let pixels = MediaDecodePixels.webm(frame.pixelBuffer, width: size.width, height: size.height,
                                                  bytesPerRow: bytesPerRow, unpremultiply: false) else { return nil }
            return image(pixels: pixels, size: size, bytesPerRow: bytesPerRow)
        }
    }

    private static func countVideoFrames(path: String, isCancelled: @escaping () -> Bool) -> Int? {
        guard let stream = openVideo(path: path, isCancelled: isCancelled) else { return nil }
        defer { stream.close() }
        for count in 0 ..< maximumFrames {
            let result = autoreleasepool { readVideo(stream, isCancelled: isCancelled) }
            switch result {
            case .success(.video)?: continue
            case .success(nil)?: return count > 0 ? count : nil
            default: return nil
            }
        }
        return nil
    }

    private static func openVideo(path: String, isCancelled: @escaping () -> Bool) -> MediaDecodeStream? {
        let result: Result<MediaDecodeStream, MediaDecodeError>? = waitForMedia(isCancelled: isCancelled) { completion in
            openIsolatedMedia(path: path, audio: false, hardware: false, completion: completion)
        }
        guard case let .success(stream)? = result else { return nil }
        return stream
    }

    private static func readVideo(_ stream: MediaDecodeStream, isCancelled: () -> Bool) -> Result<MediaDecodeOutput?, MediaDecodeError>? {
        waitForMedia(isCancelled: isCancelled) { completion in stream.read(completion: completion) }
    }

    private static func waitForMedia<ResultValue>(isCancelled: () -> Bool, call: (@escaping (ResultValue) -> Void) -> Void) -> ResultValue? {
        guard !isCancelled() else { return nil }
        let response = Atomic<ResultValue?>(value: nil)
        let ready = DispatchSemaphore(value: 0)
        let deadline = DispatchTime.now() + 10
        call { value in
            _ = response.swap(value)
            ready.signal()
        }
        while !isCancelled(), DispatchTime.now() < deadline {
            if ready.wait(timeout: .now() + .milliseconds(50)) == .success {
                return response.swap(nil)
            }
        }
        return nil
    }

    private static func writeGIF(output: StickerImageExport, frameCount: Int, frameRate: Double, isCancelled: () -> Bool,
                                 frame: (Int) -> CGImage?) -> Bool {
        guard (1 ... maximumFrames).contains(frameCount),
              let destination = CGImageDestinationCreateWithURL(output.url as CFURL, output.uniformTypeIdentifier as CFString, frameCount, nil) else { return false }
        CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        let delay = 1 / max(1, frameRate)
        let properties = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay, kCGImagePropertyGIFUnclampedDelayTime: delay]] as CFDictionary
        for index in 0 ..< frameCount {
            let added = autoreleasepool { () -> Bool in
                guard !isCancelled(), let image = frame(index) else { return false }
                CGImageDestinationAddImage(destination, image, properties)
                return true
            }
            guard added else { return false }
        }
        return !isCancelled() && CGImageDestinationFinalize(destination)
    }

    private static func image(pixels: Data, size: (width: Int, height: Int), bytesPerRow: Int) -> CGImage? {
        guard (1 ... maximumSide).contains(size.width), (1 ... maximumSide).contains(size.height),
              (size.width * 4 ... 8192).contains(bytesPerRow), pixels.count >= bytesPerRow * size.height,
              let provider = CGDataProvider(data: pixels as CFData) else { return nil }
        let bitmap = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
        return CGImage(width: size.width, height: size.height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: bytesPerRow, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmap,
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    private static func scaleImage(_ image: CGImage, size: (width: Int, height: Int)) -> CGImage? {
        guard let context = CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
        return context.makeImage()
    }
}
