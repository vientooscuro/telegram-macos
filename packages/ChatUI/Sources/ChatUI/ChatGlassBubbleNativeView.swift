import AppKit
import LoomCore
import LoomUI

final class ChatGlassBubbleNativeView: NSView {
    private let shapeMask = ChatBubbleSliceLayer()
    private let rimLayer = CALayer()
    private let rimMask = ChatBubbleSliceLayer()
    private var effect: NSView?
    private var ordering = false

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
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

    func update(appearance: ChatGlassBubbleAppearance, shape: CGImage?, insets: NSEdgeInsets, scale: CGFloat, radius: CGFloat) {
        guard scale > 0 else { return }
        if #available(macOS 26.0, *), let effect = effect as? NSGlassEffectView {
            effect.appearance = NSAppearance(named: appearance.dark ? .darkAqua : .aqua)
            effect.tintColor = appearance.tint.withAlphaComponent(appearance.tintAlpha)
        }
        guard let shape else {
            layer?.mask = nil
            layer?.cornerRadius = radius
            layer?.masksToBounds = true
            rimLayer.mask = nil
            rimLayer.backgroundColor = nil
            rimLayer.borderColor = NSColor.white.cgColor
            rimLayer.borderWidth = appearance.rimAlpha > 0 ? 1 : 0
            rimLayer.cornerRadius = radius
            rimLayer.opacity = Float(appearance.rimAlpha)
            needsLayout = true
            return
        }
        layer?.mask = shapeMask
        layer?.cornerRadius = 0
        rimLayer.borderWidth = 0
        rimLayer.backgroundColor = NSColor.white.cgColor
        rimLayer.mask = rimMask
        shapeMask.data = (shape, insets)
        rimMask.data = appearance.rim.map { ($0, insets) }
        rimLayer.opacity = Float(appearance.rimAlpha)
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

final class ChatGlassBubbleNativeControl: LoomNativeUnderlayControl {
    typealias Description = (ChatGlassBubbleAppearance, CGImage?, NSEdgeInsets, CGFloat, CGFloat)
    private let nativeView = ChatGlassBubbleNativeView(frame: .zero)
    private let resolve: (String) -> Description?
    private let availabilityChanged: (String, Bool) -> Void
    private var source: String
    private var availabilityRevision = 0
    private var availability: Bool?

    init(source: String, resolve: @escaping (String) -> Description?, availabilityChanged: @escaping (String, Bool) -> Void) {
        self.source = source
        self.resolve = resolve
        self.availabilityChanged = availabilityChanged
    }

    func underlayAvailabilityChanged(_ available: Bool) {
        availability = available
        scheduleAvailability(available)
    }

    private func scheduleAvailability(_ available: Bool) {
        availabilityRevision += 1
        let revision = availabilityRevision
        DispatchQueue.main.async { [weak self] in
            guard let self, self.availabilityRevision == revision else { return }
            self.availabilityChanged(self.source, available)
        }
    }

    var view: NSView { nativeView }

    func update(_ element: Element, theme: LoomTheme, animated: Bool) {
        let changed = source != element.style.image
        source = element.style.image
        if changed, let availability { scheduleAvailability(availability) }
        guard let (appearance, shape, insets, scale, radius) = resolve(element.style.image) else {
            nativeView.isHidden = true
            return
        }
        nativeView.isHidden = false
        nativeView.update(appearance: appearance, shape: shape, insets: insets, scale: scale, radius: radius)
    }
}
