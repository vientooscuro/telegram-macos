import Cocoa
import TGUIKit
import TelegramCore
import InAppSettings
import Postbox
import SwiftSignalKit
import VideoPreload
import TelegramMediaImages
import MediaFetchPolicy
import MediaFileSaving
import TelegramContext
import TelegramUtils
import LoomCore
import LoomTelegram
import LoomUI

final class GalleryControlsLoomLibrary {
    static let height: CGFloat = 150

    private let context: any AccountContextProtocol
    private let interactions: GalleryInteractions
    private let thumbs: GalleryThumbsLoomLibrary
    private let avatars: any GalleryPeerAvatars
    private let state: ValuePromise<Value>
    private var snapshot: [String: Value]
    private var peerId: PeerId?
    private var item: MGalleryItem?
    private var anchors: [String: Control] = [:]
    private let peerDisposable = MetaDisposable()
    private let zoomDisposable = MetaDisposable()
    private let secretMessageDisposable = MetaDisposable()
    private let secretPreferenceDisposable = MetaDisposable()
    private let isSecret: Bool
    private var secretMessage: Message?
    private var secretObservedId: MessageId?
    private var secretTimer: SwiftSignalKit.Timer?
    private var secretDisplayTimer: GallerySecretTTLPolicy.Timer?
    private var secretDisplayVideoDuration: Double?
    private var secretVideoStart: Int64?

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        formatter.timeZone = NSTimeZone.local
        return formatter
    }()

    init(context: any AccountContextProtocol, interactions: GalleryInteractions, thumbs: GalleryThumbsLoomLibrary, isSecret: Bool, onScreen: Bool = false) {
        self.context = context
        self.isSecret = isSecret
        self.interactions = interactions
        self.thumbs = thumbs
        self.avatars = GalleryHooks.shared.makePeerAvatars(context.account, thumbs.images, { _ in .avatar(18) })
        self.snapshot = [
            "phase": .string(onScreen ? "in" : "hidden"),
            "entry": .null,
            "canShare": .bool(true),
            "hasPeer": .bool(false),
            "avatar": .string(""),
            "name": .string(""),
            "author": .string(""),
            "date": .string(""),
            "zoomIn": .bool(true),
            "zoomOut": .bool(true),
            "secretVisible": .bool(false),
            "secretCanExpire": .bool(false),
            "secretLabel": .string(""),
        ]
        self.state = ValuePromise(.record(snapshot))
        secretPreferenceDisposable.set((ForkChatDiagnosticPreference.changed |> map { $0.contains(.expireTtlButton) } |> distinctUntilChanged |> deliverOnMainQueue).start(next: { [weak self] _ in
            self?.refreshSecretAccessibility()
        }))
    }

    deinit {
        peerDisposable.dispose()
        zoomDisposable.dispose()
        secretMessageDisposable.dispose()
        secretPreferenceDisposable.dispose()
        secretTimer?.invalidate()
    }

    func make() -> (libraries: LoomLibraries, images: LoomImageSource) {
        let libraries = LoomLibraries([LoomTelegramLibraries.galleryControls, LoomTelegramLibraries.galleryThumbs])
        let interactions = self.interactions
        thumbs.install(into: libraries, interactions: interactions)
        libraries.implementSource("galleryControls.state") { [self] _, _, update in
            let disposable = state.get().start(next: update)
            return { disposable.dispose() }
        }
        libraries.implementAction("galleryControls.secretTimeout") { [self] _, _ in
            guard let message = secretMessage, let timer = gallerySecretTimer(message) else { return }
            interactions.secretTimeoutPressed(message.id, timer.begin, timer.timeout, timer.kind == .autoclear)
        }
        libraries.implementAction("galleryControls.openInfo") { [self] _, _ in
            guard let peerId else { return }
            interactions.openInfo(peerId)
        }
        libraries.implementAction("galleryControls.openMessage") { _, _ in
            interactions.openMessage()
        }
        libraries.implementAction("galleryControls.share") { [self] args, call in
            guard let anchor = anchor(args.first?.text ?? "", call: call) else { return }
            interactions.share(anchor)
        }
        libraries.implementAction("galleryControls.more") { [self] args, call in
            guard let anchor = anchor(args.first?.text ?? "", call: call) else { return }
            _ = interactions.showActions(anchor)
        }
        libraries.implementAction("galleryControls.zoomIn") { _, _ in
            interactions.zoomIn()
        }
        libraries.implementAction("galleryControls.zoomOut") { _, _ in
            interactions.zoomOut()
        }
        libraries.implementAction("galleryControls.rotate") { _, _ in
            interactions.rotateLeft()
        }
        libraries.implementAction("galleryControls.fastSave") { _, _ in
            interactions.fastSave()
        }
        libraries.implementAction("galleryControls.dismiss") { _, _ in
            if let event = NSApp.currentEvent {
                _ = interactions.dismiss(event)
            } else {
                interactions.close()
            }
        }
        libraries.implementAction("galleryControls.close") { _, _ in
            interactions.close()
        }
        return (libraries, avatars)
    }

    func attach(_ loomView: @escaping () -> LoomView?) {
        thumbs.attach(loomView)
    }

    func update(_ item: MGalleryItem?) {
        updateSecret(item)
        guard let item, let interfaceState = item.entry.interfaceState else { return }
        self.item = item
        set(["entry": Self.entryFacts(item.entry)])
        peerDisposable.set((context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: interfaceState.0)) |> deliverOnMainQueue).start(next: { [weak self, weak item] enginePeer in
            guard let self, let item, let enginePeer else { return }
            let peer = enginePeer._asPeer()
            let timestamp = interfaceState.1 == 0 ? 0 : interfaceState.1 - self.context.timeDifference
            self.avatars.update([peer])
            self.peerId = peer.id
            let entryCanShare = item.entry.canShare
            self.set([
                "author": .record([
                    "title": .string(peer.displayTitle),
                    "avatar": .string(GalleryHooks.shared.peerAvatarName(peer.id)),
                    "date": .string(timestamp == 0 ? "" : Self.dateFormatter.string(from: Date(timeIntervalSince1970: timestamp))),
                ]),
                "entryCanShare": .bool(entryCanShare),
                "galleryCanShare": entryCanShare ? .bool(self.interactions.canShare()) : .null,
            ])
        }))
        zoomDisposable.set((item.magnify.get() |> deliverOnMainQueue).start(next: { [weak self, weak item] value in
            guard let self, let item else { return }
            self.set(["zoom": .record([
                "value": .double(Double(value)),
                "min": .double(Double(item.minMagnify)),
                "max": .double(Double(item.maxMagnify)),
            ])])
        }))
    }

    private func updateSecret(_ item: MGalleryItem?) {
        let id = isSecret ? item?.entry.message?.id : nil
        guard id != secretObservedId else { return }
        secretObservedId = id
        secretMessage = nil
        secretDisplayTimer = nil
        secretDisplayVideoDuration = nil
        secretVideoStart = nil
        secretTimer?.invalidate()
        secretTimer = nil
        secretMessageDisposable.set(nil)
        set(["secretVisible": .bool(false), "secretCanExpire": .bool(false), "secretLabel": .string("")])
        guard let id else { return }
        secretMessageDisposable.set((context.account.postbox.messageView(id) |> deliverOnMainQueue).start(next: { [weak self] view in
            guard let self, self.secretObservedId == id else { return }
            self.secretMessage = view.message
            self.refreshSecretTimer()
        }))
    }

    private func refreshSecretTimer() {
        secretTimer?.invalidate()
        secretTimer = nil
        guard let message = secretMessage, let timer = gallerySecretTimer(message),
              timer.begin != nil || !message.flags.contains(.Incoming) else {
            set(["secretVisible": .bool(false), "secretCanExpire": .bool(false), "secretLabel": .string("")])
            return
        }
        let duration = message.media.compactMap { ($0 as? TelegramMediaFile)?.duration }.first
        if secretDisplayTimer != timer || secretDisplayVideoDuration != duration {
            secretDisplayTimer = timer
            secretDisplayVideoDuration = duration
            secretVideoStart = duration != nil && timer.begin != nil && timer.timeout != Int32.max ? Int64(Date().timeIntervalSince1970) : nil
        }
        set(["secretVisible": .bool(true)])
        refreshSecretAccessibility()
        refreshSecretLabel()
        guard timer.begin != nil, timer.timeout != Int32.max else { return }
        secretTimer = SwiftSignalKit.Timer(timeout: 1, repeat: true, completion: { [weak self] in
            self?.refreshSecretLabel()
        }, queue: .mainQueue())
        secretTimer?.start()
    }

    private func refreshSecretAccessibility() {
        let canExpire = secretMessage.flatMap(gallerySecretTimer).map {
            GallerySecretTTLPolicy.canExpire(timer: $0, enabled: ForkChatDiagnosticPreference.expireTtlButton.isEnabled)
        } ?? false
        set(["secretCanExpire": .bool(canExpire)])
    }

    private func refreshSecretLabel() {
        guard let message = secretMessage, let timer = gallerySecretTimer(message) else { return }
        set(["secretLabel": .string(GallerySecretTTLPolicy.label(timer: timer, now: Int64(Date().timeIntervalSince1970), videoDuration: secretDisplayVideoDuration, videoStart: secretVideoStart))])
    }

    func animateIn() {
        set(["phase": .string("in")])
    }

    func animateOut() {
        set(["phase": .string("out")])
    }

    private static func entryFacts(_ entry: GalleryEntry) -> Value {
        switch entry {
        case let .instantMedia(media, _):
            return .record(["kind": .string("instantMedia"), "media": mediaFacts(media.media)])
        case let .message(entry):
            let message = entry.message
            let ad = message?.adAttribute != nil
            return .record([
                "kind": .string("message"),
                "ad": .bool(ad),
                "secret": .bool(message?.containsSecretMedia == true),
                "copyProtected": .bool(message?.isCopyProtected() == true),
                "media": ad ? .null : mediaFacts(message?.anyMedia, messageDetails: true),
            ])
        case let .photo(_, _, photo, _, _, _, _, _, _):
            return .record(["kind": .string("photo"), "videoCount": .int(photo.videoRepresentations.count)])
        case let .media(media, _, _):
            return .record(["kind": .string("media"), "media": mediaFacts(media)])
        case .secureIdDocument:
            return .record(["kind": .string("secureIdDocument")])
        }
    }

    private static func mediaFacts(_ media: (any Media)?, messageDetails: Bool = false) -> Value {
        if media is TelegramMediaImage {
            return .record(["kind": .string("image")])
        }
        if let file = media as? TelegramMediaFile {
            let video = file.isVideo
            return .record([
                "kind": .string("file"),
                "video": .bool(video),
                "graphic": .bool(messageDetails && !video && file.isGraphicFile),
                "hls": .bool(messageDetails && video && isHLSVideo(file: file)),
            ])
        }
        if let webpage = media as? TelegramMediaWebpage {
            let playable: Bool
            if messageDetails, case let .Loaded(content) = webpage.content {
                playable = GalleryHooks.shared.isExternalVideoPlayable(content)
            } else {
                playable = false
            }
            return .record(["kind": .string("webpage"), "playable": .bool(playable)])
        }
        return .null
    }

    private func set(_ values: [String: Value]) {
        for (key, value) in values {
            snapshot[key] = value
        }
        state.set(.record(snapshot))
    }

    private func anchor(_ id: String, call: LoomCall) -> Control? {
        guard let view = call.origin as? LoomView, let element = view.element(id: id) else { return nil }
        let control: Control
        if let current = anchors[id], current.superview === view {
            control = current
        } else {
            anchors[id]?.removeFromSuperview()
            control = Control(frame: .zero)
            control.userInteractionEnabled = false
            view.addSubview(control)
            anchors[id] = control
        }
        control.frame = view.rect(of: element)
        return control
    }
}
