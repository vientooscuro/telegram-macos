import Foundation
import PlatformServices
import LoomCore
import LoomUI

final class ChatGlassBubbleNativeControl: LoomHostProvider, LoomNativeUnderlayControl {
    typealias Description = (ChatGlassBubbleAppearance, PlatformEdgeInsets, CGFloat, CGFloat)
    let nativeHost: LoomHost
    private let nativeView: PlatformMaskedGlass
    private let resolve: (String) -> Description?
    private let availabilityChanged: (String, Bool) -> Void
    private var source: String
    private var availabilityRevision = 0
    private var availability: Bool?

    init?(source: String, resolve: @escaping (String) -> Description?, availabilityChanged: @escaping (String, Bool) -> Void) {
        guard let factory = Platform.current.glass as? PlatformMaskedGlassFactory else { return nil }
        let surface = factory.makeMaskedGlass()
        guard let host = surface as? LoomHost else { return nil }
        self.nativeHost = host
        self.nativeView = surface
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

    func update(_ element: Element, theme: LoomTheme, animated: Bool) {
        let changed = source != element.style.image
        source = element.style.image
        if changed, let availability { scheduleAvailability(availability) }
        guard let (appearance, insets, scale, radius) = resolve(element.style.image) else {
            nativeHost.isHidden = true
            return
        }
        nativeHost.isHidden = false
        nativeView.update(tint: appearance.tint, tintAlpha: appearance.tintAlpha, dark: appearance.dark, shape: appearance.shape,
                          rim: appearance.rim, rimAlpha: appearance.rimAlpha, insets: insets, scale: scale, radius: radius)
    }
}
