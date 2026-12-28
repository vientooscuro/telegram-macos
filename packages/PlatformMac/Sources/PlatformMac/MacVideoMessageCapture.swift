import AVFoundation
import PlatformServices

enum MacVideoMessageSample {
    case video(CMSampleBuffer)
    case audio(CMSampleBuffer, Float)
    case failed(PlatformCameraFailure)
}

protocol MacVideoMessageSource: AnyObject {
    var preview: AnyObject { get }
    func start(_ receive: @escaping (MacVideoMessageSample) -> Void)
    func stop()
}

final class MacVideoMessageCapture: PlatformVideoMessageCapture {
    private(set) var side: Int
    private let source: MacVideoMessageSource
    private let queue: DispatchQueue
    private let decoration: () -> PlatformVideoMessageDecoration?
    private let notify: (PlatformVideoMessageEvent) -> Void
    private var settings: (video: [String: Any], audio: [String: Any])
    private var renderer: MacVideoMessageRenderer?
    private var audioFormat: CMFormatDescription?
    private var writer: MacVideoMessageWriter?
    private var firstFrame: CMTime?
    private var warmUp = 10, take = 0
    private var isReady = false, isWriting = false, isStopped = false, hasThumbnail = false

    init(source: MacVideoMessageSource, settings: (video: [String: Any], audio: [String: Any]), queue: DispatchQueue,
         decoration: @escaping () -> PlatformVideoMessageDecoration?, notify: @escaping (PlatformVideoMessageEvent) -> Void) {
        (self.source, self.settings, self.queue, self.decoration, self.notify) = (source, settings, queue, decoration, notify)
        side = settings.video[AVVideoWidthKey] as? Int ?? 0
    }

    deinit { stop() }

    var preview: AnyObject { source.preview }
    private var camera: MacVideoMessageCamera? { source as? MacVideoMessageCamera }
    var cameraID: String? { camera?.device?.uniqueID }
    private var cameraChanged = false
    private var zoom: CGFloat = 1

    func configure(camera: String?, microphone: String?, side: Int?, frameRate: Int32?) {
        self.camera?.selection = (camera, microphone, frameRate)
        if let side, side == 480 || side == 640 {
            self.side = side
            self.camera?.captureSide = side
            settings.video[AVVideoWidthKey] = side
            settings.video[AVVideoHeightKey] = side
            if var compression = settings.video[AVVideoCompressionPropertiesKey] as? [String: Any] {
                compression[AVVideoCleanApertureKey] = nil
                settings.video[AVVideoCompressionPropertiesKey] = compression
            }
        }
    }

    func selectCamera(_ id: String) -> Bool {
        guard !isStopped, camera?.select(id) == true else { return false }
        cameraChanged = true
        return true
    }

    func focus(at point: CGPoint) { camera?.focus(at: point) }

    func zoom(to factor: CGFloat) {
        zoom = factor
        renderer?.zoom = factor
        camera?.showZoom(factor)
    }

    func start() {
        DispatchQueue.global(qos: .userInitiated).async(execute: MacVideoMessageRenderer.prepare)
        source.start { [weak self] in self?.receive($0) }
    }

    func begin(_ path: String) {
        guard let renderer, let audioFormat, !isStopped else { return }
        take += 1
        let url = URL(fileURLWithPath: path), writer = MacVideoMessageWriter(url: url) { [weak self, queue, take] event in
            queue.async {
                guard let self, take == self.take, self.writer != nil else { return }
                switch event {
                case .prepared: self.notify(.prepared)
                case .finished:
                    self.writer = nil
                    self.notify(.ended(seconds: MacVideoMessageMovies.duration(of: AVURLAsset(url: url)) ?? 0))
                case .failed:
                    (self.writer, self.isWriting) = (nil, false)
                    self.notify(.failed(.unavailable))
                }
            }
        }
        (self.writer, isWriting) = (writer, true)
        writer.prepare(videoFormat: renderer.format, videoSettings: settings.video, audioFormat: audioFormat, audioSettings: settings.audio)
    }

    func end() {
        isWriting = false
        writer?.finish()
    }

    func stop() {
        guard !isStopped else { return }
        isStopped = true
        if isWriting {
            isWriting = false
            writer?.cancel()
            writer = nil
        }
        source.stop()
    }

    private func receive(_ sample: MacVideoMessageSample) {
        guard !isStopped else { return }
        if case let .failed(reason) = sample { return notify(.failed(reason)) }
        guard warmUp == 0 else { return warmUp -= 1 }
        switch sample {
        case let .video(buffer):
            guard let format = CMSampleBufferGetFormatDescription(buffer) else { return }
            if renderer == nil || cameraChanged {
                cameraChanged = false
                renderer = MacVideoMessageRenderer(input: format, decoration: decoration())
                renderer?.zoom = zoom
                renderer?.mirrored = camera?.device?.position != .back
                guard renderer != nil else { return notify(.failed(.unavailable)) }
                getReady()
            } else if isWriting, let camera = CMSampleBufferGetImageBuffer(buffer) {
                record(camera, at: CMSampleBufferGetPresentationTimeStamp(buffer))
            }
        case let .audio(buffer, level):
            audioFormat = CMSampleBufferGetFormatDescription(buffer)
            guard isWriting, let writer else { return getReady() }
            writer.append(audio: buffer)
            notify(.level(level, seconds: writer.duration))
        case .failed: break
        }
    }

    private func getReady() {
        guard !isReady, renderer != nil, audioFormat != nil else { return }
        isReady = true
        notify(.ready)
    }

    private func record(_ camera: CVPixelBuffer, at time: CMTime) {
        let elapsed = (time - (firstFrame ?? time)).seconds
        firstFrame = firstFrame ?? time
        guard let picture = renderer?.render(camera, decorationFrame: elapsed.isFinite ? Int(max(0, elapsed) * 30) : 0) else { return }
        if !hasThumbnail, let image = PlatformImage(videoFrame: picture) {
            hasThumbnail = true
            notify(.thumbnail(image))
        }
        writer?.append(picture, at: time)
    }
}

final class MacVideoMessageCamera: MacVideoMessageSource {
    private final class Hold {
        var layer: AVCaptureVideoPreviewLayer?
        init(_ layer: AVCaptureVideoPreviewLayer) { self.layer = layer }
    }

    private let session = AVCaptureSession()
    private let layer: AVCaptureVideoPreviewLayer
    private let queue: DispatchQueue
    private let video = AVCaptureVideoDataOutput(), audio = AVCaptureAudioDataOutput()
    private var samples: MacCaptureSamples?
    private var losses: [PlatformObservation] = []
    private var cameraLoss: PlatformObservation?
    var selection: (camera: String?, microphone: String?, fps: Int32?) = (nil, nil, nil)
    var captureSide = 500
    private var cameraInput: AVCaptureDeviceInput?
    var device: AVCaptureDevice? { cameraInput?.device }
    private var receiveLoss: (() -> Void)?
    private var zoom: CGFloat = 1

    init(queue: DispatchQueue) {
        self.queue = queue
        layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
    }

    var preview: AnyObject { layer }

    func start(_ receive: @escaping (MacVideoMessageSample) -> Void) {
        let samples = MacCaptureSamples { [audio] buffer, connection in
            if connection.output === audio {
                receive(.audio(buffer, connection.audioChannels.map { ($0.averagePowerLevel + 60) / 60 }.max() ?? 0))
            } else {
                receive(.video(buffer))
            }
        }
        self.samples = samples
        guard MacCapturePermissions.authorization(.video) != .denied, MacCapturePermissions.authorization(.audio) != .denied else { return receive(.failed(.permissionDenied)) }
        let microphone = selection.microphone.flatMap { AVCaptureDevice(uniqueID: $0) } ?? Self.microphone()
        guard let camera = selection.camera.flatMap({ AVCaptureDevice(uniqueID: $0) }) ?? Self.camera(), microphone != nil || camera.hasMediaType(.muxed) else { return receive(.failed(.unavailable)) }
        session.beginConfiguration()
        session.sessionPreset = session.canSetSessionPreset(.hd1280x720) ? .hd1280x720 : .medium
        let devices = [camera, microphone].compactMap { $0 }
        for device in devices {
            guard let input = try? AVCaptureDeviceInput(device: device) else { continue }
            if !device.supportsSessionPreset(session.sessionPreset) { session.sessionPreset = .high }
            if session.canAddInput(input) {
                session.addInput(input)
                if device === camera { cameraInput = input }
            }
        }
        video.alwaysDiscardsLateVideoFrames = false
        video.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
            kCVPixelBufferMetalCompatibilityKey as String: true, kCVPixelBufferWidthKey as String: captureSide, kCVPixelBufferHeightKey as String: captureSide,
        ]
        video.setSampleBufferDelegate(samples, queue: queue)
        audio.setSampleBufferDelegate(samples, queue: queue)
        for output in [video, audio] as [AVCaptureOutput] where session.canAddOutput(output) { session.addOutput(output) }
        session.commitConfiguration()
        let lost = { [queue] in queue.async { receive(.failed(.deviceRemoved)) } }
        receiveLoss = lost
        if let microphone { losses = [MacMicrophone.observeLoss(of: microphone, in: session, lost)] }
        configure(camera)
        session.startRunning()
        if !session.isRunning { receive(.failed(.unavailable)) }
    }

    private func configure(_ camera: AVCaptureDevice) {
        if let connection = layer.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = camera.position != .back
        }
        cameraLoss?.cancel()
        if let receiveLoss { cameraLoss = MacMicrophone.observeLoss(of: camera, in: session, receiveLoss) }
        guard let fps = selection.fps else { return }
        func side(_ format: AVCaptureDevice.Format) -> Int {
            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return Int(min(size.width, size.height))
        }
        for rate in fps == 60 ? [60, 30] : [30] {
            for size in [captureSide, 480] {
                guard let format = camera.formats.filter({ format in
                    side(format) >= size && format.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= Double(rate) && $0.maxFrameRate >= Double(rate) }
                }).min(by: { side($0) < side($1) }), (try? camera.lockForConfiguration()) != nil else { continue }
                defer { camera.unlockForConfiguration() }
                session.beginConfiguration()
                camera.activeFormat = format
                if #available(macOS 15, *), format.isAutoVideoFrameRateSupported { camera.isAutoVideoFrameRateEnabled = false }
                let duration = CMTime(value: 1, timescale: Int32(rate))
                camera.activeVideoMinFrameDuration = duration
                camera.activeVideoMaxFrameDuration = duration
                session.commitConfiguration()
                return
            }
        }
    }

    func select(_ id: String) -> Bool {
        guard let old = cameraInput, let camera = AVCaptureDevice(uniqueID: id), camera.hasMediaType(.video),
              camera.isConnected, !camera.isSuspended, let input = try? AVCaptureDeviceInput(device: camera) else { return false }
        session.beginConfiguration()
        session.removeInput(old)
        let accepted = session.canAddInput(input)
        let chosen = accepted ? input : old
        if session.canAddInput(chosen) { session.addInput(chosen) } else { receiveLoss?() }
        session.commitConfiguration()
        cameraInput = chosen
        configure(chosen.device)
        return accepted
    }

    func showZoom(_ factor: CGFloat) {
        zoom = factor
        DispatchQueue.main.async { [layer] in layer.setAffineTransform(CGAffineTransform(scaleX: factor, y: factor)) }
    }

    func focus(at point: CGPoint) {
        guard #available(macOS 10.15, *), let device, device.supportsFocus else { return }
        DispatchQueue.main.async { [weak self, layer, queue, zoom] in
            let local = CGPoint(x: layer.bounds.midX + (point.x - 0.5) * layer.bounds.width / zoom,
                                y: layer.bounds.midY + (point.y - 0.5) * layer.bounds.height / zoom)
            let target = layer.captureDevicePointConverted(fromLayerPoint: local)
            queue.async { [weak self] in
                guard self?.device === device, (try? device.lockForConfiguration()) != nil else { return }
                defer { device.unlockForConfiguration() }
                device.focusPointOfInterest = target
                device.focusMode = device.isFocusModeSupported(.autoFocus) ? .autoFocus : .continuousAutoFocus
            }
        }
    }

    func stop() {
        receiveLoss = nil
        cameraLoss?.cancel()
        losses.forEach { $0.cancel() }
        losses = []
        video.setSampleBufferDelegate(nil, queue: nil)
        audio.setSampleBufferDelegate(nil, queue: nil)
        let hold = Hold(layer), session = session
        queue.async {
            session.stopRunning()
            DispatchQueue.main.async { hold.layer = nil }
        }
    }

    private static func camera() -> AVCaptureDevice? {
        let connected = AVCaptureDevice.devices(for: .video).filter { $0.isConnected && !$0.isSuspended }
        let preferred = connected.isEmpty ? [] : [AVCaptureDevice.default(for: .video)].compactMap { $0 }
        return (preferred + connected).first { $0.isConnected && !$0.isSuspended && ($0.position == .front || $0.position == .unspecified) } ?? AVCaptureDevice.default(for: .muxed)
    }

    private static func microphone() -> AVCaptureDevice? {
        ([Platform.current.captureDevices.defaultMicrophone as? AVCaptureDevice].compactMap { $0 } + AVCaptureDevice.devices(for: .audio)).first { $0.isConnected && !$0.isSuspended }
    }
}
