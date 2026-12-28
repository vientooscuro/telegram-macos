import AppKit
import ImageDecodeXPC
import Postbox
import SwiftSignalKit
import TelegramCore
import TelegramUtils
import LoomUI

enum PanelStickerFrameRenderer {
    private static let size = CGSize(width: 256, height: 256)

    static func image(postbox: Postbox, file: TelegramMediaFile) -> Signal<CGImage?, NoError> {
        let reference = FileMediaReference.standalone(media: file)
        let signal: Signal<ImageDataTransformation, NoError>
        if file.isAnimatedSticker || file.isVideoSticker {
            signal = chatMessageAnimatedSticker(
                postbox: postbox,
                file: reference,
                small: false,
                scale: 1,
                size: size,
                fetched: true,
                isVideo: file.isVideoSticker
            )
        } else {
            signal = chatMessageSticker(
                postbox: postbox,
                file: reference,
                small: false,
                scale: 1,
                fetched: true
            )
        }
        let frames = signal
        |> mapToSignal { transformation -> Signal<CGImage?, NoError> in
            guard transformation.data.fullSizeComplete, let data = transformation.data.fullSizeData else { return .single(nil) }
            return Signal { subscriber in
                var options = ImageDecodeOptions()
                options.maxPixelSize = 256
                options.sourceIdentity = transformation.data.fullSizeIdentity
                let task = ImageDecodeClient.shared.decodeWithRetry(data, options: options) { result in
                    let rendered = result?.image.flatMap { image -> CGImage? in
                        guard let canvas = CGContext(data: nil, width: 256, height: 256, bitsPerComponent: 8, bytesPerRow: 0,
                                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
                        canvas.setFillColor(gray: 1, alpha: 1)
                        canvas.fill(CGRect(origin: .zero, size: size))
                        let scale = 256 / CGFloat(max(image.width, image.height))
                        let width = CGFloat(image.width) * scale, height = CGFloat(image.height) * scale
                        canvas.draw(image, in: CGRect(x: (256 - width) / 2, y: (256 - height) / 2, width: width, height: height))
                        return canvas.makeImage()
                    }
                    subscriber.putNext(rendered)
                    subscriber.putCompletion()
                }
                return ActionDisposable { task.cancel() }
            }
        }
        return PanelFirstValuePolicy.apply(frames, timeout: 30, queue: Queue.concurrentDefaultQueue())
    }
}
