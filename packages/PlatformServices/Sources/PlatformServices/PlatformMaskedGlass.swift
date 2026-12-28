import Foundation

public protocol PlatformMaskedGlass: AnyObject {
    func update(tint: PlatformColor, tintAlpha: CGFloat, dark: Bool, shape: PlatformImage?, rim: PlatformImage?, rimAlpha: CGFloat, insets: PlatformEdgeInsets, scale: CGFloat, radius: CGFloat)
}

public protocol PlatformMaskedGlassFactory: AnyObject {
    func makeMaskedGlass() -> PlatformMaskedGlass
    func rim(shape: PlatformImage, scale: CGFloat) -> PlatformImage?
}
