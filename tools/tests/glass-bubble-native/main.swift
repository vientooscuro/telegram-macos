import AppKit

typealias LoomHost = NSView
protocol LoomHostProvider: AnyObject { var nativeHost: LoomHost { get } }
extension LoomHostProvider { var view: NSView { nativeHost } }
protocol LoomNativeControl: AnyObject {
    var view: NSView { get }
    func update(_ element: Element, theme: LoomTheme, animated: Bool)
}
protocol LoomNativeUnderlayControl: LoomNativeControl {
    func underlayAvailabilityChanged(_ available: Bool)
}
struct Element {
    struct Style { let image: String }
    let style: Style
}
struct LoomTheme {}

let app = NSApplication.shared
let host = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
host.wantsLayer = true
let media = NSView(frame: host.bounds)
host.addSubview(media)
let bubble = MacMaskedGlass(frame: NSRect(x: 0, y: 0, width: 120, height: 40))
host.addSubview(bubble)
precondition(host.subviews.first === bubble)
let appearance = ChatGlassBubbleAppearance(tint: .red, tintAlpha: 0.3, shape: nil, rim: nil, rimAlpha: 0.5, dark: false)
bubble.update(tint: .red, tintAlpha: 0.3, dark: false, shape: nil, rim: nil, rimAlpha: 0.5, insets: NSEdgeInsets(), scale: 1, radius: 12)
bubble.layoutSubtreeIfNeeded()
precondition(bubble.layer?.cornerRadius == 12)
precondition(bubble.hitTest(NSPoint(x: 1, y: 1)) == nil)
if #available(macOS 26.0, *) {
    let effect = bubble.subviews.compactMap { $0 as? NSGlassEffectView }.first
    precondition(effect?.style == .clear)
    precondition(effect?.frame.height == 100)
}
let bitmap = CGContext(data: nil, width: 11, height: 11, bitsPerComponent: 8, bytesPerRow: 0,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
bitmap.setFillColor(NSColor.white.cgColor)
bitmap.fill(CGRect(x: 1, y: 1, width: 9, height: 9))
let shape = bitmap.makeImage()!
bubble.update(tint: .red, tintAlpha: 0.3, dark: false, shape: PlatformImage(shape), rim: nil, rimAlpha: 0.5, insets: NSEdgeInsets(top: 5, left: 5, bottom: 5, right: 5), scale: 1, radius: 0)
precondition(bubble.layer?.mask?.contents != nil)
precondition(bubble.layer?.cornerRadius == 0)
precondition(bubble.layer?.mask?.contentsCenter.width ?? 0 > 0)
let other = NSView(frame: host.bounds)
host.addSubview(other)
precondition(host.subviews.first === bubble)
bubble.removeFromSuperview()
host.addSubview(bubble)
precondition(host.subviews.first === bubble)
var entries: [String: ChatGlassBubbleNativeControl.Description] = [
    "a": (appearance, NSEdgeInsets(), 1, 12),
    "b": (appearance, NSEdgeInsets(), 1, 7)
]
var availability: [(String, Bool)] = []
let control = ChatGlassBubbleNativeControl(source: "a", resolve: { entries[$0] }, availabilityChanged: { availability.append(($0, $1)) })!
control.underlayAvailabilityChanged(false)
control.update(Element(style: .init(image: "a")), theme: LoomTheme(), animated: false)
precondition(control.view.layer?.cornerRadius == 12 && !control.view.isHidden)
entries["a"] = nil
control.update(Element(style: .init(image: "b")), theme: LoomTheme(), animated: false)
control.underlayAvailabilityChanged(true)
RunLoop.main.run(until: Date().addingTimeInterval(0.01))
precondition(availability.count == 1 && availability[0].0 == "b" && availability[0].1)
entries["a"] = (appearance, NSEdgeInsets(), 1, 12)
control.update(Element(style: .init(image: "a")), theme: LoomTheme(), animated: false)
RunLoop.main.run(until: Date().addingTimeInterval(0.01))
precondition(availability.count == 2 && availability[1].0 == "a" && availability[1].1)
control.update(Element(style: .init(image: "b")), theme: LoomTheme(), animated: false)
control.update(Element(style: .init(image: "a")), theme: LoomTheme(), animated: false)
RunLoop.main.run(until: Date().addingTimeInterval(0.01))
precondition(availability.count == 3 && availability[2].0 == "a" && availability[2].1)
precondition(control.view.layer?.cornerRadius == 12 && !control.view.isHidden)
entries.removeAll()
control.update(Element(style: .init(image: "b")), theme: LoomTheme(), animated: false)
precondition(control.view.isHidden)
print("Glass bubble native view passed")
