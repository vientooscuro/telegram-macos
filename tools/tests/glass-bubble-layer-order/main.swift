import AppKit
import LoomCore
import LoomCompiler
import LoomUI

final class Control: LoomNativeControl {
    let view = NSView()
    func update(_ element: Element, theme: LoomTheme, animated: Bool) {}
}

let app = NSApplication.shared
let document = try LoomCompiler.compile("""
ScrollView(.vertical) {
    ZStack(alignment: .topLeading) {
        Media("glass").frame(width: 180, height: 80).id("glass")
        Text("test").offset(x: 20, y: 20).id("text").aboveNatives()
        Media("other").frame(width: 30, height: 30).offset(x: 120, y: 20).id("other")
    }.frame(width: 200, height: 500)
}.frame(width: 200, height: 100).id("history")
""")
let view = LoomView(document: document, frame: CGRect(x: 0, y: 0, width: 200, height: 100))
view.media = { _, _ in Control() }
view.mediaFollowsScroll = true
view.aboveNativesInScrolls = true
view.liftsContentOverMedia = true
let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: true)
window.contentView = view
view.updateNow()
var glass: Element?
var text: Element?
view.runtime.root.forEachDescendant {
    if $0.style.id == "glass" { glass = $0 }
    if $0.style.id == "text" { text = $0 }
}
let marker = view.nativeView(for: glass!)!
let mirror = marker.superview!
precondition(!(mirror is NSClipView))
precondition(!(mirror.superview is NSScrollView))
var layer = text?.renderObject as? CALayer
var raised = false
while let current = layer {
    if String(describing: type(of: current)).contains("NSViewBackingLayer") { raised = true }
    layer = current.superlayer
}
precondition(raised)
mirror.postsFrameChangedNotifications = true
var frameY: CGFloat?
var keysAtFrame: [String] = []
let observer = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: mirror, queue: nil) { _ in
    frameY = marker.convert(marker.bounds, to: view).minY
    keysAtFrame = mirror.layer?.animationKeys() ?? []
}
defer { NotificationCenter.default.removeObserver(observer) }
var during: CGFloat?
view.onScroll = { _ in during = marker.convert(marker.bounds, to: view).minY }
view.scroll(view.firstScroll()!, by: 40)
precondition(during == 0)
precondition(marker.convert(marker.bounds, to: view).minY == -40)
precondition(frameY == -40)
frameY = nil
precondition(view.scroll(id: "history", toOffset: 120, animated: true))
precondition(frameY == -120)
precondition(keysAtFrame.isEmpty)
precondition(!(mirror.layer?.animationKeys() ?? []).isEmpty)
print("Loom scroll ordering reproduced")
