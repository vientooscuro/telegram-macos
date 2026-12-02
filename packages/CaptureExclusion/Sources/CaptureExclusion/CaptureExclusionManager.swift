import Foundation
import AppKit
import ObjcUtils

public final class CaptureExclusionManager {

    public init() {
    }

    public struct Token: Hashable {
        public let id: UUID
        public init(id: UUID) {
            self.id = id
        }
    }

    private enum ExclusionSource {
        case fullWindow
        case view(WeakViewRef)
    }

    private struct ExclusionEntry {
        public let window: NSWindow
        public let source: ExclusionSource
    }

    private static var entries: [Token: ExclusionEntry] = [:]
    private static var windowTokens: [ObjectIdentifier: Set<Token>] = [:]
    private static var trackedWindows: [ObjectIdentifier: WeakWindowRef] = [:]
    private static var observations: [Token: [NSObjectProtocol]] = [:]
    private var ownedTokens: Set<Token> = []
    static var applyExclusion: (NSWindow, CGRect, Bool) -> Bool = setWindowCaptureExclusion

    static func resetApplyExclusion() {
        applyExclusion = setWindowCaptureExclusion
    }

    public func addRequiredWindowExclusion(for window: NSWindow) -> Token? {
        let token = Token(id: UUID())
        insertEntry(token, entry: ExclusionEntry(window: window, source: .fullWindow))
        guard reapply(for: window) else {
            removeExclusion(token, for: window)
            return nil
        }
        return token
    }

    public func addExclusion(for window: NSWindow) -> Token {
        let token = Token(id: UUID())
        let entry = ExclusionEntry(window: window, source: .fullWindow)
        insertEntry(token, entry: entry)
        reapply(for: window)
        return token
    }

    public func addExclusion(for window: NSWindow, view: NSView) -> Token {
        let token = Token(id: UUID())
        let entry = ExclusionEntry(window: window, source: .view(WeakViewRef(view)))
        insertEntry(token, entry: entry)

        var observers: [NSObjectProtocol] = []
        let reapplyBlock: (Notification) -> Void = { [weak self, weak window] _ in
            guard let window = window else { return }
            self?.reapply(for: window)
        }

        view.postsFrameChangedNotifications = true
        observers.append(NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification,
            object: view,
            queue: .main,
            using: reapplyBlock
        ))

        if let scrollView = view.enclosingScrollView {
            observers.append(NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView,
                queue: .main,
                using: reapplyBlock
            ))
            observers.append(NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: scrollView.contentView,
                queue: .main,
                using: reapplyBlock
            ))
        }

        if let superview = view.superview {
            superview.postsFrameChangedNotifications = true
            observers.append(NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: superview,
                queue: .main,
                using: reapplyBlock
            ))
        }

        Self.observations[token] = observers
        reapply(for: window)
        return token
    }

    public func forceReapply(for window: NSWindow) {
        DispatchQueue.main.async {
            self.reapply(for: window)
        }
    }

    public func removeExclusion(_ token: Token, for window: NSWindow) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.removeExclusion(token, for: window) }
            return
        }
        guard ownedTokens.remove(token) != nil, let entry = Self.entries.removeValue(forKey: token) else { return }
        removeObservers(for: token)

        let window = entry.window
        let key = ObjectIdentifier(window)
        Self.windowTokens[key]?.remove(token)
        if Self.windowTokens[key]?.isEmpty == true {
            Self.windowTokens.removeValue(forKey: key)
            Self.trackedWindows.removeValue(forKey: key)
            _ = Self.applyExclusion(window, .zero, false)
        } else {
            _ = reapply(for: window)
        }
    }

    public func cleanup() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.cleanup() }
            return
        }
        for token in Array(ownedTokens) {
            if let window = Self.entries[token]?.window {
                removeExclusion(token, for: window)
            }
        }
    }

    private func insertEntry(_ token: Token, entry: ExclusionEntry) {
        Self.entries[token] = entry
        ownedTokens.insert(token)
        let key = ObjectIdentifier(entry.window)
        if Self.windowTokens[key] == nil {
            Self.windowTokens[key] = []
            Self.trackedWindows[key] = WeakWindowRef(entry.window)
        }
        Self.windowTokens[key]!.insert(token)
    }

    @discardableResult
    private func reapply(for window: NSWindow) -> Bool {
        let key = ObjectIdentifier(window)
        guard let tokens = Self.windowTokens[key], !tokens.isEmpty else { return false }

        var combined: CGRect?
        for token in tokens {
            guard let entry = Self.entries[token] else { continue }
            let rect: CGRect
            switch entry.source {
            case .fullWindow:
                rect = CGRect(x: 0, y: 0, width: 32767, height: 32767)
            case .view(let weakView):
                guard let view = weakView.view, view.window === window else { continue }

                guard let superview = view.superview else { continue }
                let windowRect = superview.convert(view.frame, to: nil)
                if windowRect.isEmpty { continue }
                rect = CGRect(
                    x: windowRect.origin.x,
                    y: window.frame.height - windowRect.maxY,
                    width: windowRect.width,
                    height: windowRect.height
                )
            }
            if let existing = combined {
                combined = existing.union(rect)
            } else {
                combined = rect
            }
        }

        guard let combined else { return false }
        return Self.applyExclusion(window, combined, true)
    }

    private func removeObservers(for token: Token) {
        if let tokenObservers = Self.observations.removeValue(forKey: token) {
            for observer in tokenObservers {
                NotificationCenter.default.removeObserver(observer)
            }
        }
    }
}

private final class WeakWindowRef {
    public weak var window: NSWindow?
    public init(_ window: NSWindow) { self.window = window }
}

private final class WeakViewRef {
    public weak var view: NSView?
    public init(_ view: NSView) { self.view = view }
}

public protocol CaptureExclusionContextProviding: AnyObject {
    var captureExclusionManager: CaptureExclusionManager { get }
}

public func accountCaptureExclusionManager(for context: AnyObject) -> CaptureExclusionManager? {
    return (context as? CaptureExclusionContextProviding)?.captureExclusionManager
}
