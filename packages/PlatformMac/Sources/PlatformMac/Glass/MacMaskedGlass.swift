import AppKit
import PlatformServices
import MacPixels

extension MacGlassFactory: PlatformMaskedGlassFactory {
    func makeMaskedGlass() -> PlatformMaskedGlass { MacMaskedGlass(frame: .zero) }

    func rim(shape: PlatformImage, scale: CGFloat) -> PlatformImage? {
        guard let image = shape.cgImage, let rim = MacGlassRim.image(shape: image, scale: scale) else { return nil }
        return PlatformImage(rim, scale: scale)
    }
}

final class MacMaskedGlass: GlassContentView, PlatformMaskedGlass {
    private let shapeMask = CALayer()
    private let rimLayer = CALayer()
    private let rimMask = CALayer()
    private var effect: NSView?
    private var ordering = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        layer?.mask = shapeMask
        if #available(macOS 26.0, *) {
            let effect = NSGlassEffectView(frame: .zero)
            effect.style = .clear
            addSubview(effect, positioned: .below, relativeTo: nil)
            self.effect = effect
        }
        rimLayer.backgroundColor = NSColor.white.cgColor
        rimLayer.mask = rimMask
        layer?.addSublayer(rimLayer)
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        guard let superview, !ordering else { return }
        ordering = true
        superview.addSubview(self, positioned: .below, relativeTo: nil)
        ordering = false
    }

    func update(tint: PlatformColor, tintAlpha: CGFloat, dark: Bool, shape: PlatformImage?, rim: PlatformImage?, rimAlpha: CGFloat, insets: PlatformEdgeInsets, scale: CGFloat, radius: CGFloat) {
        guard scale > 0 else { return }
        if #available(macOS 26.0, *), let effect = effect as? NSGlassEffectView {
            effect.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            effect.tintColor = tint.nsColor.withAlphaComponent(tintAlpha)
        }
        guard let shape = shape?.cgImage else {
            layer?.mask = nil
            layer?.cornerRadius = radius
            layer?.masksToBounds = true
            rimLayer.mask = nil
            rimLayer.backgroundColor = nil
            rimLayer.borderColor = NSColor.white.cgColor
            rimLayer.borderWidth = rimAlpha > 0 ? 1 : 0
            rimLayer.cornerRadius = radius
            rimLayer.opacity = Float(rimAlpha)
            needsLayout = true
            return
        }
        layer?.mask = shapeMask
        layer?.cornerRadius = 0
        rimLayer.borderWidth = 0
        rimLayer.backgroundColor = NSColor.white.cgColor
        rimLayer.mask = rimMask
        let width = CGFloat(shape.width) / scale, height = CGFloat(shape.height) / scale
        let center = CGRect(x: (insets.left + 0.49) / width, y: (insets.top + 0.49) / height,
                            width: max(0.02, width - insets.left - insets.right - 0.98) / width,
                            height: max(0.02, height - insets.top - insets.bottom - 0.98) / height)
        for mask in [shapeMask, rimMask] {
            mask.contentsScale = scale
            mask.contentsCenter = center
        }
        shapeMask.contents = shape
        rimMask.contents = rim?.cgImage
        rimLayer.opacity = Float(rimAlpha)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shapeMask.frame = bounds
        rimLayer.frame = bounds
        rimMask.frame = bounds
        let height = max(100, bounds.height)
        effect?.frame = CGRect(x: 0, y: (bounds.height - height) / 2, width: bounds.width, height: height)
        CATransaction.commit()
    }
}
