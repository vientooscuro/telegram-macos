import AppKit

private final class ChatGlassBubbleRimEntry: NSObject {
    let shape: CGImage
    let rim: CGImage
    let scale: CGFloat

    init(shape: CGImage, rim: CGImage, scale: CGFloat) {
        self.shape = shape
        self.rim = rim
        self.scale = scale
    }
}

enum ChatGlassBubbleRim {
    private static let cache: NSCache<NSNumber, ChatGlassBubbleRimEntry> = {
        let cache = NSCache<NSNumber, ChatGlassBubbleRimEntry>()
        cache.countLimit = 64
        return cache
    }()

    static func image(shape: CGImage, scale: CGFloat) -> CGImage? {
        guard scale.isFinite, scale > 0, scale <= 4 else { return nil }
        let key = NSNumber(value: ObjectIdentifier(shape).hashValue)
        if let entry = cache.object(forKey: key), entry.shape === shape, entry.scale == scale {
            return entry.rim
        }
        let width = shape.width
        let height = shape.height
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        let radius = max(1, Int(scale.rounded()))
        context.draw(shape, in: rect)
        context.setBlendMode(.destinationIn)
        for dx in -radius...radius {
            for dy in -radius...radius where (dx != 0 || dy != 0) && dx * dx + dy * dy <= radius * radius {
                context.draw(shape, in: rect.offsetBy(dx: CGFloat(dx), dy: CGFloat(dy)))
            }
        }
        guard let eroded = context.makeImage() else { return nil }
        context.setBlendMode(.copy)
        context.clear(rect)
        context.draw(shape, in: rect)
        context.setBlendMode(.destinationOut)
        context.draw(eroded, in: rect)
        guard let result = context.makeImage() else { return nil }
        cache.setObject(ChatGlassBubbleRimEntry(shape: shape, rim: result, scale: scale), forKey: key)
        return result
    }
}
