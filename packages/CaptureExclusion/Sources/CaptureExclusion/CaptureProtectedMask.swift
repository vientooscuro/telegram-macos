import AppKit
import AVFoundation
import CoreVideo

public enum CaptureProtectedMask {
    public static func update(on view: NSView, enabled: Bool) {
        if enabled {
            _ = enable(on: view, covering: CGRect(origin: .zero, size: view.bounds.size))
        } else if let layer = view.layer, layer.mask is MaskLayer {
            layer.mask = nil
        }
    }

    public static func enable(on view: NSView, covering frame: CGRect) -> Bool {
        guard #available(macOS 10.15, *), let layer = view.layer else { return false }
        if let mask = layer.mask as? MaskLayer {
            if mask.frame != frame { mask.frame = frame }
            return true
        }
        guard layer.mask == nil, let sample = Self.opaqueSample else { return false }
        let mask = MaskLayer()
        mask.preventsCapture = true
        mask.videoGravity = .resize
        mask.frame = frame
        layer.mask = mask
        if #available(macOS 14.0, *) {
            mask.sampleBufferRenderer.enqueue(sample)
        } else {
            mask.enqueue(sample)
        }
        return true
    }

    private final class MaskLayer: AVSampleBufferDisplayLayer {
        override func action(forKey event: String) -> CAAction? {
            return NSNull()
        }
    }

    private static let opaqueSample: CMSampleBuffer? = {
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        var pixelBuffer: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, 16, 16, kCVPixelFormatType_32BGRA, attributes, &pixelBuffer) == kCVReturnSuccess,
              let pixelBuffer,
              CVPixelBufferLockBaseAddress(pixelBuffer, []) == kCVReturnSuccess else {
            return nil
        }
        guard let pixels = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
            return nil
        }
        memset(pixels, 255, CVPixelBufferGetDataSize(pixelBuffer))
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])

        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixelBuffer, formatDescriptionOut: &format) == noErr,
              let format else {
            return nil
        }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixelBuffer, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample) == noErr,
              let sample,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary],
              let attachment = attachments.first else {
            return nil
        }
        attachment[kCMSampleAttachmentKey_DisplayImmediately] = true
        return sample
    }()
}
