import AppKit
import ImageDecodeXPC
import Postbox
import SwiftSignalKit
import TelegramCore
import TelegramUtils
import TGUIKit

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
                onlyFullSize: true,
                isVideo: file.isVideoSticker
            )
        } else {
            signal = chatMessageSticker(
                postbox: postbox,
                file: reference,
                small: false,
                scale: 1,
                fetched: true,
                onlyFullSize: true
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
                    let rendered: CGImage?
                    if let image = result?.image {
                        rendered = generateImage(size, contextGenerator: { size, context in
                            context.setFillColor(NSColor.white.cgColor)
                            context.fill(CGRect(origin: .zero, size: size))
                            let fitted = image.size.aspectFitted(size)
                            let rect = CGRect(x: (size.width - fitted.width) / 2, y: (size.height - fitted.height) / 2, width: fitted.width, height: fitted.height)
                            context.draw(image, in: rect)
                        }, scale: 1)
                    } else {
                        rendered = nil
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
