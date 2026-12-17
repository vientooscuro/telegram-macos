import AppKit
import AVFoundation
import AppAnalytics
import Foundation
import InAppSettings
import LoomCore
import LoomTelegram
import LoomUI
import SwiftSignalKit
import TGUIKit
import GIFPlayer
import MediaSenderTypes
import TelegramTheme
import MediaRecorder

enum VideoRecorderLoomLibrary {
    struct Context {
        let state: ChatRecordingVideoState
        let sendMedia: ([MediaSenderContainer]) -> Void
        let sendRecordedMedia: (([MediaSenderContainer], AnalyticsRecordingRequest?) -> Void)?
    }

    struct Screen {
        let libraries: LoomLibraries
        let images: LoomImageSource
        let preview: VideoRecorderLoomPreview

        var media: LoomNativeControlFactory {
            { [preview] element, _ in
                element.style.image == "videoRecorder:preview" ? preview : nil
            }
        }

        init(libraries: LoomLibraries, preview: VideoRecorderLoomPreview) {
            self.libraries = libraries
            self.preview = preview
            let images = LoomImagePipeline()
            images.register("videoRecorder:shadow") { _, _, _, deliver in
                deliver(TelegramThemeHooks.shared.image(.iconVideoMessageShadow).precomposed(), true)
                return nil
            }
            self.images = images
        }
    }

    static func make(context: Context) -> Screen {
        let libraries = LoomLibraries([LoomTelegramLibraries.videoRecorder])
        let preview = VideoRecorderLoomPreview()
        let capture = Capture(context: context)
        let state = context.state
        let pipeline = state.pipeline
        preview.focus = { [weak pipeline] point in pipeline?.focus(at: point) }
        preview.zoomChanged = { [weak pipeline] zoom in pipeline?.setSoftwareZoom(zoom) }

        libraries.implementSource("videoRecorder.cameras") { _, _, update in
            let disposable = (pipeline.cameraState.get() |> deliverOnMainQueue).start(next: { cameras in
                preview.canFocus = cameras.canFocus
                preview.mirrored = cameras.mirrored
                update(.list(cameras.devices.map { .record(["id": .string($0.id), "title": .string($0.name), "selected": .bool($0.id == cameras.selected)]) }))
            })
            return { disposable.dispose() }
        }
        libraries.implementAction("videoRecorder.selectCamera") { args, _ in
            guard let id = args.first?.asString else { return }
            pipeline.selectCamera(id: id)
        }

        libraries.implementSource("videoRecorder.status") { _, _, update in
            var revision = 0
            let disposable = (pipeline.statePromise.get() |> deliverOnMainQueue).start(next: { status in
                capture.status = status
                revision += 1
                update(.record(["kind": .string(statusCase(of: status)), "revision": .int(revision)]))
            })
            return { disposable.dispose() }
        }
        libraries.implementSource("videoRecorder.duration") { args, _, update in
            guard args[0].isTruthy else { return {} }
            let disposable = (pipeline.powerAndDuration.get() |> deliverOnMainQueue).start(next: { _, duration in
                update(.double(duration))
            })
            return { disposable.dispose() }
        }
        libraries.implementSource("videoRecorder.countdown") { _, _, update in
            let disposable = capture.countdownValue.get().start(next: { value in
                if value == 3 {
                    preview.showLive()
                }
                update(value.map(Value.int) ?? .null)
            })
            return { disposable.dispose() }
        }
        libraries.implementSource("videoRecorder.previewCommands") { _, _, update in
            var revision = 0
            let disposable = (state.previewCommands.get() |> deliverOnMainQueue).start(next: { command in
                revision += 1
                let trimRange = command.trimRange.map {
                    Value.record(["lowerBound": .double($0.lowerBound), "upperBound": .double($0.upperBound)])
                }
                update(.record([
                    "trimRange": trimRange ?? .null,
                    "seekTo": .double(command.seekTo),
                    "play": .bool(command.play),
                    "revision": .int(revision)
                ]))
            })
            return { disposable.dispose() }
        }
        libraries.implementAction("videoRecorder.start") { _, _ in
            preview.attach(pipeline.session)
            capture.start()
        }
        libraries.implementAction("videoRecorder.showLive") { _, _ in
            state.analyticsRecordingJourney?.started()
            state.analyticsRecordingJourney?.resumed()
            preview.showLive()
        }
        libraries.implementAction("videoRecorder.showPaused") { _, _ in
            guard case let .paused(info) = capture.status else { return }
            state.analyticsRecordingJourney?.paused()
            preview.showPaused(info.path)
        }
        libraries.implementAction("videoRecorder.showFinished") { _, _ in
            guard case let .finishRecording(path, _, _, thumb) = capture.status else { return }
            preview.showFinished(path, thumbnail: thumb)
        }
        libraries.implementAction("videoRecorder.seekPreview") { args, _ in
            guard let seek = args[1].asDouble, seek.isFinite else { return }
            var range: Range<Double>?
            if case let .list(bounds) = args[0], bounds.count == 2,
               let lower = bounds[0].asDouble, lower.isFinite,
               let upper = bounds[1].asDouble, upper.isFinite, upper >= lower {
                range = lower ..< upper
            }
            preview.seekPreview(range: range, to: seek, play: args[2].isTruthy)
        }
        libraries.implementAction("videoRecorder.saveThumbnail") { _, _ in
            guard case let .madeThumbnail(thumbnail) = capture.status else { return }
            _ = MediaRecorderHooks.shared.saveBlurredThumbnail?(thumbnail, NSTemporaryDirectory() + "video_last_thumbnail.jpg")
        }
        libraries.implementAction("videoRecorder.stopCapture") { _, _ in
            capture.stopCapture()
        }
        libraries.implementAction("videoRecorder.fail") { _, _ in
            capture.failPreparation()
        }
        libraries.implementAction("videoRecorder.cancel") { _, _ in
            capture.cancelCountdown()
            state.cancel()
        }
        libraries.implementAction("videoRecorder.submitAtLimit") { args, call in
            call.send(args[0].text, [.bool(capture.submitAtLimit())])
        }
        return Screen(libraries: libraries, preview: preview)
    }

    private static func statusCase(of status: VideoCameraRecordingStatus) -> String {
        switch status {
        case .idle: return "idle"
        case .startingRecording: return "startingRecording"
        case .recording: return "recording"
        case .paused: return "paused"
        case .madeThumbnail: return "madeThumbnail"
        case .stoppingRecording: return "stoppingRecording"
        case .finishRecording: return "finishRecording"
        case .stopped: return "stopped"
        case .failed: return "failed"
        }
    }

    private final class Capture {
        let context: Context
        var status: VideoCameraRecordingStatus = .idle
        let countdownValue = ValuePromise<Int?>(nil, ignoreRepeated: true)
        private var isCapturing = false
        private var countdown = RoundVideoRecordingCountdown()
        private let countdownPreparation = MetaDisposable()
        private var countdownTimer: Foundation.Timer?
        private var deactivationObserver: NSObjectProtocol?

        init(context: Context) {
            self.context = context
        }

        func start() {
            guard !isCapturing else { return }
            isCapturing = true
            let state = context.state
            guard ForkMediaPreference.roundVideoCountdown.isEnabled else {
                state.start()
                return
            }
            deactivationObserver = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                self.stopCapture()
                self.context.state.cancel()
            }
            countdownPreparation.set((state.pipeline.countdownReady.get() |> filter { $0 } |> take(1) |> deliverOnMainQueue).start(next: { [weak self] _ in
                self?.beginCountdown()
            }))
            state.pipeline.start(waitForCountdown: true)
        }

        private func beginCountdown() {
            guard isCapturing, !context.state.didRequestStop else { return }
            countdown.start(at: ProcessInfo.processInfo.systemUptime)
            countdownValue.set(3)
            let timer = Foundation.Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                guard let self, let remaining = self.countdown.remaining(at: ProcessInfo.processInfo.systemUptime) else { return }
                if self.context.state.didRequestStop || remaining == 0 {
                    self.cancelCountdown()
                    if !self.context.state.didRequestStop {
                        self.context.state.pipeline.completeCountdown()
                    }
                } else {
                    self.countdownValue.set(remaining)
                }
            }
            countdownTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }

        func cancelCountdown() {
            countdownPreparation.set(nil)
            countdown.cancel()
            countdownTimer?.invalidate()
            countdownTimer = nil
            countdownValue.set(nil)
            if let observer = deactivationObserver {
                NotificationCenter.default.removeObserver(observer)
                deactivationObserver = nil
            }
        }

        func stopCapture() {
            guard isCapturing else { return }
            isCapturing = false
            cancelCountdown()
            context.state.pipeline.stopCapture()
        }

        func failPreparation() {
            if !context.state.claimedDurationLimitData {
                context.state.analyticsRecordingJourney?.fail(.preparation)
            }
        }

        func submitAtLimit() -> Bool {
            let state = context.state
            guard !state.didRequestStop, !state.pauseAtDurationLimitIfNeeded(),
                  let recordedData = state.claimDurationLimitData() else { return false }
            let pipeline = state.pipeline
            let journey = state.analyticsRecordingJourney
            let request = journey?.prepareSubmission(via: .durationLimit)
            let data = request?.observingPreparation(recordedData) ?? recordedData
            let sendRecordedMedia = context.sendRecordedMedia
            let sendMedia = context.sendMedia
            state.stop()
            let finalStatus = pipeline.statePromise.get() |> filter { status in
                switch status {
                case .finishRecording, .stopped, .failed: return true
                default: return false
                }
            } |> take(1) |> deliverOnMainQueue
            _ = finalStatus.start(next: { status in
                if case .failed = status {
                    journey?.fail(.preparation)
                }
            })
            _ = data.start(next: { media in
                if let sendRecordedMedia {
                    sendRecordedMedia(media, request)
                } else {
                    request?.end()
                    sendMedia(media)
                }
            }, completed: {
                withExtendedLifetime(pipeline) {}
            })
            return true
        }

        deinit {
            stopCapture()
            countdownPreparation.dispose()
        }
    }
}

final class VideoRecorderLoomPreview: NSView, LoomNativeControl {
    private let capture = AVCaptureVideoPreviewLayer()
    private let placeholder = CALayer()
    private let finishedPlayer = GIFPlayerView()
    private var pausedLayer: AVPlayerLayer?
    private var pausedItemRange: Range<Double>?
    private var pausedTrimRange: Range<Double>?
    private var pausedPath: String?
    private var pausedEndObserver: NSObjectProtocol?
    private var seekGeneration = 0
    var focus: ((CGPoint) -> Void)?
    var zoomChanged: ((CGFloat) -> Void)?
    var canFocus = false
    var mirrored = true {
        didSet { updateMirroring() }
    }
    private var zoom: CGFloat = 1
    private var pinchStart: TimeInterval?

    var view: NSView { self }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        if #available(macOS 10.15, *) {
            layer?.cornerCurve = .continuous
        }
        finishedPlayer.isHidden = true
        finishedPlayer.autoresizingMask = [.width, .height]
        addSubview(finishedPlayer)
        placeholder.contents = TelegramThemeHooks.shared.image(.videoMessagePlaceholder).precomposed()
        placeholder.actions = ["opacity": NSNull()]
        layer?.addSublayer(placeholder)
        capture.videoGravity = .resizeAspectFill
        capture.opacity = 0
        capture.actions = ["opacity": NSNull()]
        layer?.addSublayer(capture)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    func update(_ element: Element, theme: LoomTheme, animated: Bool) {}

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layer?.cornerRadius = bounds.width / 2
        capture.bounds = bounds
        capture.position = CGPoint(x: bounds.midX, y: bounds.midY)
        placeholder.frame = NSRect(x: bounds.midX - 150, y: bounds.midY - 150, width: 300, height: 300)
        pausedLayer?.frame = bounds
    }

    override func mouseDown(with event: NSEvent) {
        guard ForkMediaPreference.roundVideoFocusOnTap.isEnabled, canFocus, capture.opacity > 0, let root = layer else {
            super.mouseDown(with: event)
            return
        }
        if #available(macOS 10.15, *) {
            let point = convert(event.locationInWindow, from: nil)
            let cameraPoint = capture.captureDevicePointConverted(fromLayerPoint: capture.convert(point, from: root))
            focus?(cameraPoint)
        }
    }

    override func magnify(with event: NSEvent) {
        guard capture.opacity > 0 else { super.magnify(with: event); return }
        if event.phase.contains(.began) { pinchStart = ProcessInfo.processInfo.systemUptime }
        applyZoom(RoundVideoCameraPolicy.zoom(zoom, magnification: event.magnification))
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            let duration = pinchStart.map { ProcessInfo.processInfo.systemUptime - $0 }
            pinchStart = nil
            if RoundVideoCameraPolicy.resetsZoom(alwaysReset: ForkMediaPreference.roundVideoAlwaysResetZoom.isEnabled, keepZoom: ForkMediaPreference.staticRoundVideoZoom.isEnabled, cancelled: event.phase.contains(.cancelled), duration: duration) { applyZoom(1) }
        }
    }

    private func applyZoom(_ value: CGFloat) {
        zoom = value
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        capture.setAffineTransform(CGAffineTransform(scaleX: value, y: value))
        CATransaction.commit()
        zoomChanged?(value)
    }

    func attach(_ session: AVCaptureSession) {
        capture.session = session
        updateMirroring()
    }

    private func updateMirroring() {
        if let connection = capture.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = mirrored
        }
    }

    func showLive() {
        finishedPlayer.set(data: nil)
        finishedPlayer.isHidden = true
        capture.opacity = 1
        if let layer = removePausedPlayer() {
            layer.opacity = 0
            layer.animateAlpha(from: 1, to: 0, duration: 0.3, completion: { [weak layer] _ in
                layer?.removeFromSuperlayer()
            })
        } else {
            placeholder.opacity = 0
            placeholder.animateAlpha(from: 1, to: 0, duration: 0.3)
        }
    }

    func showPaused(_ path: String) {
        finishedPlayer.set(data: nil)
        finishedPlayer.isHidden = true
        placeholder.opacity = 0
        capture.opacity = 0
        guard path != pausedPath else { return }

        removePausedPlayer()?.removeFromSuperlayer()
        pausedPath = path
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        if let times = asset.tracks(withMediaType: .video).first?.timeRange,
           times.start.seconds.isFinite, times.end.seconds.isFinite,
           times.end.seconds > times.start.seconds {
            pausedItemRange = times.start.seconds ..< times.end.seconds
        }
        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        player.actionAtItemEnd = .pause

        let playerLayer = AVPlayerLayer(player: player)
        playerLayer.videoGravity = .resizeAspectFill
        playerLayer.backgroundColor = NSColor.black.cgColor
        playerLayer.frame = bounds
        layer?.addSublayer(playerLayer)
        pausedLayer = playerLayer
        pausedEndObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.seekPreview(range: self.pausedTrimRange, to: self.pausedTrimRange?.lowerBound ?? 0, play: true)
        }
        player.play()
    }

    func showFinished(_ path: String, thumbnail: CGImage?) {
        removePausedPlayer()?.removeFromSuperlayer()
        capture.removeFromSuperlayer()
        finishedPlayer.set(data: AVGifData.dataFrom(path))
        finishedPlayer.isHidden = false
        placeholder.contents = thumbnail
        placeholder.opacity = 0
        placeholder.animateAlpha(from: 1, to: 0, duration: 0.2)
    }

    func seekPreview(range: Range<Double>?, to seconds: Double, play: Bool) {
        guard let player = pausedLayer?.player, let item = player.currentItem else { return }
        pausedTrimRange = range
        seekGeneration += 1
        let generation = seekGeneration
        if let range {
            item.forwardPlaybackEndTime = time(range.upperBound, duration: item.duration.seconds)
        } else {
            item.forwardPlaybackEndTime = .invalid
            player.pause()
        }
        guard item.status == .readyToPlay || play else { return }
        player.seek(to: time(seconds, duration: item.duration.seconds), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak player] finished in
            DispatchQueue.main.async {
                guard finished, play, self?.seekGeneration == generation else { return }
                player?.play()
            }
        }
    }

    private func time(_ seconds: Double, duration: Double) -> CMTime {
        var position = seconds
        if duration.isFinite, duration > 0 {
            position = min(position, duration - 0.05)
        }
        if let range = pausedItemRange {
            position = max(range.lowerBound, min(position, range.upperBound - 0.05))
        }
        return CMTime(seconds: max(0, position), preferredTimescale: 1000)
    }

    private func removePausedPlayer() -> AVPlayerLayer? {
        seekGeneration += 1
        if let pausedEndObserver {
            NotificationCenter.default.removeObserver(pausedEndObserver)
        }
        let layer = pausedLayer
        layer?.player?.pause()
        pausedLayer = nil
        pausedEndObserver = nil
        pausedPath = nil
        pausedTrimRange = nil
        pausedItemRange = nil
        return layer
    }

    deinit {
        removePausedPlayer()?.removeFromSuperlayer()
    }
}
