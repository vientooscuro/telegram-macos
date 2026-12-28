import Foundation

final class PortableVideoMessageCapture: PlatformVideoMessageCapture {
    struct Source {
        let layer: PlatformVideoSurface
        let devices: PlatformCaptureDevices
        let permissions: PlatformCapturePermissions
        let makeSession: (String) -> PlatformCameraSession?
        let makeWriter: (URL, PlatformMovieFormat) -> PlatformMovieWriter?
    }

    private(set) var side: Int
    private(set) var cameraID: String?
    var preview: AnyObject { source.layer }
    private let source: Source
    private let mirror: MirroredVideoSurface
    private var cameraChanged = false
    private var zoom: CGFloat = 1
    private let kilobits: (video: Int, audio: Int)
    private let queue: DispatchQueue
    private let decoration: () -> PlatformVideoMessageDecoration?
    private let notify: (PlatformVideoMessageEvent) -> Void
    private let feed: PortableCameraFeed
    private var session: PlatformCameraSession?
    private var renderer: PortableVideoMessageRenderer?
    private var soundRate: Int?
    private var take: PortableMovieTake?
    private var firstFrame: Int64?
    private var warmUp = 10
    private var state = (isReady: false, isWriting: false, isStopped: false, hasThumbnail: false)

    init(_ source: Source, side: Int = 300, kilobits: (video: Int, audio: Int), queue: DispatchQueue, now: @escaping () -> Int64 = { Int64(clamping: DispatchTime.now().uptimeNanoseconds) },
         decoration: @escaping () -> PlatformVideoMessageDecoration?, notify: @escaping (PlatformVideoMessageEvent) -> Void) {
        (self.source, self.side, self.kilobits, self.queue, self.decoration, self.notify) = (source, side, kilobits, queue, decoration, notify)
        mirror = MirroredVideoSurface(source.layer)
        feed = PortableCameraFeed(devices: source.devices, now: now)
    }

    deinit { stop() }

    func configure(camera: String?, microphone: String?, side: Int?, frameRate: Int32?) {
        cameraID = camera
        if let side, side == 480 || side == 640 { self.side = side }
    }

    func zoom(to factor: CGFloat) { zoom = factor.isFinite ? min(4, max(1, factor)) : 1 }

    func selectCamera(_ id: String) -> Bool {
        guard !state.isStopped, session != nil, source.devices.cameras(includingMuxed: false).contains(where: {
            $0.uniqueID == id && $0.isConnected && !$0.isSuspended
        }), let replacement = source.makeSession(id) else { return false }
        session?.stop()
        session = replacement
        cameraID = id
        cameraChanged = true
        show(replacement)
        return true
    }

    func start() {
        guard session == nil, !state.isStopped else { return }
        guard source.permissions.status(of: .video) != .denied, source.permissions.status(of: .audio) != .denied else { return fail(.permissionDenied) }
        let cameras = source.devices.cameras(includingMuxed: false).filter { $0.isConnected && !$0.isSuspended }, usual = cameraID ?? source.devices.defaultCamera?.uniqueID
        guard let camera = cameras.first(where: { $0.uniqueID == usual }) ?? cameras.first, let session = source.makeSession(camera.uniqueID) else { return fail(.unavailable) }
        self.session = session
        cameraID = camera.uniqueID
        feed.connect(on: queue, hearsSound: true) { [weak self] event in self?.receive(event) }
        feed.addSound()
        feed.start()
        guard feed.soundRate != nil else { return fail(.unavailable) }
        show(session)
    }

    private func show(_ session: PlatformCameraSession) {
        session.start { [feed] event in
            switch event {
            case let .frame(frame, _): feed.show(frame)
            case .failed: feed.stop()
            }
        }
    }

    func begin(_ path: String) {
        guard let renderer, let soundRate, take == nil, !state.isStopped else { return }
        let url = URL(fileURLWithPath: path), format = PlatformMovieFormat(width: side, height: side, look: renderer.look, soundRate: soundRate, videoKilobits: kilobits.video, audioKilobits: kilobits.audio)
        try? FileManager.default.removeItem(at: url)
        guard let take = PortableMovieTake(url, format: format, makeWriter: source.makeWriter) else { return fail(.unavailable) }
        (self.take, state.isWriting) = (take, true)
        queue.async { [weak self] in
            guard let self, self.take === take else { return }
            self.notify(.prepared)
        }
    }

    func end() {
        guard let take, state.isWriting else { return }
        state.isWriting = false
        guard take.startedAt != nil else {
            take.discard()
            queue.async { [weak self] in self?.close(take, .ended(seconds: 0)) }
            return
        }
        take.finish(at: take.end, on: queue) { [weak self] seconds in
            self?.close(take, seconds.map { .ended(seconds: $0) } ?? .failed(.unavailable))
        }
    }

    func stop() {
        guard !state.isStopped else { return }
        state.isStopped = true
        if state.isWriting {
            state.isWriting = false
            take?.discard()
            take = nil
        }
        session?.stop()
        mirror.clear()
        feed.stop()
    }

    private func close(_ take: PortableMovieTake, _ event: PlatformVideoMessageEvent) {
        guard self.take === take else { return }
        self.take = nil
        notify(event)
    }

    private func lose(_ take: PortableMovieTake) {
        state.isWriting = false
        take.discard()
        close(take, .failed(.unavailable))
    }

    private func fail(_ reason: PlatformCameraFailure) {
        queue.async { [weak self] in
            guard let self, !self.state.isStopped else { return }
            self.notify(.failed(reason))
        }
    }

    private func receive(_ event: PortableCameraFeed.Event) {
        guard !state.isStopped else { return }
        switch event {
        case let .frame(raw, time):
            let frame = zoom > 1 ? raw.centerCrop(zoom) : raw
            mirror.show(frame)
            guard warmUp == 0 else { return warmUp -= 1 }
            if renderer == nil || cameraChanged {
                cameraChanged = false
                renderer = PortableVideoMessageRenderer(frame, side: side, decoration: decoration())
                guard renderer != nil else { return notify(.failed(.unavailable)) }
                getReady()
            } else if state.isWriting, let take {
                if !take.append(at: time, frame: { render(frame, at: time) }) { lose(take) }
            }
        case let .sound(bytes, time):
            guard warmUp == 0 else { return warmUp -= 1 }
            soundRate = soundRate ?? feed.soundRate
            guard state.isWriting, let take else { return getReady() }
            if !take.append(sound: bytes, at: time, limit: .max) { return lose(take) }
            notify(.level(Self.level(bytes), seconds: take.soundSeconds))
        case .silent, .ended: notify(.failed(.deviceRemoved))
        }
    }

    private func getReady() {
        guard !state.isReady, renderer != nil, soundRate != nil else { return }
        state.isReady = true
        notify(.ready)
    }

    private func render(_ frame: PlatformVideoFrame, at time: Int64) -> PlatformVideoFrame? {
        let first = firstFrame ?? time
        guard let picture = renderer?.render(frame, decorationFrame: Int(max(0, time - first) / 33_333_333)) else {
            feed.stop()
            return nil
        }
        firstFrame = first
        if !state.hasThumbnail, let image = picture.image {
            state.hasThumbnail = true
            notify(.thumbnail(image))
        }
        return picture
    }

    private static func level(_ bytes: [UInt8]) -> Float {
        let count = bytes.count / 2
        guard count > 0 else { return 0 }
        let power = (0 ..< count).reduce(0.0) { sum, index in
            let sample = Double(Int16(bitPattern: UInt16(bytes[2 * index]) | UInt16(bytes[2 * index + 1]) << 8)) / 32_768
            return sum + sample * sample
        } / Double(count)
        return Float(min(1, max(0, (10 * log10(max(power, 1e-12)) + 60) / 60)))
    }
}

private extension PlatformVideoFrame {
    func centerCrop(_ factor: CGFloat) -> PlatformVideoFrame {
        let w = max(16, Int(CGFloat(width) / factor) / 2 * 2)
        let h = max(16, Int(CGFloat(height) / factor) / 2 * 2)
        guard w <= width, h <= height else { return self }
        let x = (width - w) / 4 * 2, y = (height - h) / 4 * 2
        let luma = width * height, stride = (width + 1) / 2
        var output: [UInt8] = []
        output.reserveCapacity(Self.bytes(width: w, height: h))
        for (start, row, scale) in [(0, width, 1), (luma, stride, 2), (luma + stride * ((height + 1) / 2), stride, 2)] {
            for index in 0 ..< h / scale {
                let left = start + (y / scale + index) * row + x / scale
                output += planes[left ..< left + w / scale]
            }
        }
        return PlatformVideoFrame(width: w, height: h, look: look, planes: output) ?? self
    }
}
