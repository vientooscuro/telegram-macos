import AppKit

public typealias PlatformColor = NSColor
public typealias PlatformEdgeInsets = NSEdgeInsets
typealias LoomPixelImage = CGImage
extension NSColor { var nsColor: NSColor { self } }

public struct PlatformImage {
    let cgImage: CGImage?
    init(_ image: CGImage, scale: CGFloat = 1) { cgImage = image }
}

final class MacGlassFactory {}
struct Platform {
    static let current = Platform()
    let glass: AnyObject = MacGlassFactory()
    func image(_ image: CGImage) -> PlatformImage? { PlatformImage(image) }
}
