import Cocoa
import Foundation
import TGUIKit
import TelegramCore
import Postbox
import SwiftSignalKit
import ColorPalette
import InAppSettings
import TelegramTheme
import TelegramContext
import TelegramUtils
import AudioRecording
import LottieRenderHooks
import ObjcUtils
import AVFoundation

private let videoCameraRetainedBufferCount:Int = 16;

private let roundVideoPlaneFrameCount = 27

private let roundVideoDecorationQueue = Queue(name: "org.telegram.InstantVideoDecoration", qos: .userInitiated)

private let roundVideoDecorationBudget: TimeInterval = 1.5

public struct RoundVideoCameraState: Equatable {
    public struct Device: Equatable {
        public let id: String
        public let name: String
    }
    public var devices: [Device] = []
    public var selected: String?
    public var canFocus = false
    public var mirrored = true
}

private func roundVideoDecoration(deadline: CFAbsoluteTime) -> (watermark: CGImage, planeFrames: CGImage)? {
    guard let watermark = NSImage(named: "RoundVideoCorner")?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
        return nil
    }
    guard let data = NSDataAsset(name: "PlaneLogoPlain")?.data, let animation = LottieRenderHooks.shared.makeRendererFromData(data, nil, 5 * 1024 * 1024) else {
        return nil
    }
    let frameSize = 68
    let bytesPerRow = frameSize * 4
    let frameByteCount = bytesPerRow * frameSize
    var bytes = Data(count: frameByteCount * roundVideoPlaneFrameCount)
    let rendered = bytes.withUnsafeMutableBytes { buffer -> Bool in
        guard let base = buffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
            return false
        }
        for index in 0 ..< roundVideoPlaneFrameCount {
            let remaining = deadline - CFAbsoluteTimeGetCurrent()
            guard remaining > 0, animation.renderFrameWaiting(with: Int32(index * 2), into: base.advanced(by: index * frameByteCount), width: Int32(frameSize), height: Int32(frameSize), bytesPerRow: Int32(bytesPerRow), timeout: remaining) else {
                return false
            }
        }
        return true
    }
    guard rendered else {
        return nil
    }
    let bitmapInfo = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
    guard let provider = CGDataProvider(data: bytes as CFData), let planeFrames = CGImage(width: frameSize, height: frameSize * roundVideoPlaneFrameCount, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmapInfo, provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
        return nil
    }
    return (watermark, planeFrames)
}

public class VideoRecorderPipeline : NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, VideoCameraMovieRecorderDelegate, AVCaptureAudioDataOutputSampleBufferDelegate  {
    
    
    public func movieRecorderDidFinishPreparing(_ recorder: any VideoCameraMovieRecorder) {
        VideoRecorderPipeline.queue.async {
            guard recorder === self.recorder else { return }
            self.recorderPreparing = false
            if self.finishAfterPrepare {
                self.finishAfterPrepare = false
                self.recorder?.finishRecording()
            }
        }
    }
    
    public func movieRecorder(_ recorder: any VideoCameraMovieRecorder, didFailWithError error: Error?) {
        guard recorder === self.recorder, !isDiscarded else { return }
        recorderPreparing = false
        finishAfterPrepare = false
        finishPending = false
        status = .failed
    }
    
    public func movieRecorderDidFinishRecording(_ recorder: any VideoCameraMovieRecorder) {
        VideoRecorderPipeline.queue.async {
            guard recorder === self.recorder, self.finishPending, !self.isDiscarded else { return }
            self.finishPending = false
            if let duration = recordingVideoDuration(AVURLAsset(url: self.currentURL)) {
                self.segments.append(self.currentURL)
                self.completedDuration += duration
            }
            self.lastSegmentDuration = 0
            
            switch self.status {
            case .startingRecording, .recording, .madeThumbnail:
                self.composedRecording { [weak self] result in
                    guard let self, !self.isDiscarded, self.isPaused else { return }
                    guard let (path, duration) = result else {
                        self.status = .failed
                        return
                    }
                    self.status = .paused(info: ChatRecordingPreviewData(path: path, duration: duration, waveform: nil, thumb: self.thumbnail))
                }
            case .stoppingRecording:
                if self.completedDuration >= 0.5 {
                    self.finishWithComposedResult()
                } else {
                    self.dispose()
                }
            default:
                self.finishWithComposedResult()
            }
        }
    }
    
    
    
    private var videoDeviceInput: AVCaptureDeviceInput?
    private let videoOutput = AVCaptureVideoDataOutput()
    private var videoConnection:AVCaptureConnection?
    private var videoDevice: AVCaptureDevice?
    private var cameraObservers: [NSObjectProtocol] = []
    
    private var audioDeviceInput: AVCaptureDeviceInput?
    private let audioOutput = AVCaptureAudioDataOutput()
    private var audioConnection:AVCaptureConnection?
    private var audioDevice: AVCaptureDevice?

    
    private var outputVideoFormatDescription: CMFormatDescription?
    private var outputAudioFormatDescription: CMFormatDescription?
    
    public private(set) var thumbnail:CGImage?
    
    public let session: AVCaptureSession = AVCaptureSession()
    
    public let config: VideoMessageConfig
    private var recordingProfile: RoundVideoRecordingProfile?
    private var recordingSourceSide: Int?
    var outputSide: Int {
        recordingProfile?.outputSide ?? MediaRecorderHooks.shared.videoMessageSide?() ?? 480
    }
    public let countdownReady = ValuePromise<Bool>(false, ignoreRepeated: true)
    public let cameraState = ValuePromise<RoundVideoCameraState>(RoundVideoCameraState(), ignoreRepeated: true)
    private var waitsForCountdown = false
    
    private var status: VideoCameraRecordingStatus = .idle {
        didSet {
            statePromise.set(status)
        }
    }
    
    public let statePromise:ValuePromise<VideoCameraRecordingStatus> = ValuePromise(.idle, ignoreRepeated: true)
    public let powerAndDuration: Promise<(Float, Double)> = Promise()
    
    public var pausedInfo: Signal<ChatRecordingPreviewData?, NoError> {
        return statePromise.get() |> map { state in
            if case let .paused(info) = state {
                return info
            }
            return nil
        } |> distinctUntilChanged
    }
    
    private let renderer: (any VideoCameraGLRenderer)?
    private let decoration: Atomic<(watermark: CGImage, planeFrames: CGImage)?> = Atomic(value: nil)
    private var renderingEnabled: Bool = false

    private var recorder: (any VideoCameraMovieRecorder)?
    
    
    private let path: String
    private let url:URL
    private var currentURL: URL
    private var segments: [URL] = []
    private var derivedFiles: [String] = []
    private var composedFile: String?
    private var compositionRequestId = UUID()
    private var sentPath: String?
    private var isDiscarded: Bool = false
    private var completedDuration: Double = 0
    private var lastSegmentDuration: Double = 0
    private var isPaused: Bool = false
    private var recorderPreparing: Bool = false
    private var finishAfterPrepare: Bool = false
    private var finishPending: Bool = false
    private let composeDisposable = MetaDisposable()
    
    private var currentSegmentDuration: Double {
        let duration = recorder?.videoDuration() ?? 0
        return duration.isNaN ? 0 : duration
    }
    
    private var resultDuration: Int = 0
    private var decorationStartTime: CMTime?

    private static let queue: Queue = Queue(name: "org.telegram.InstantVideoQueue")
    
    private let startRecordAfterAudioBuffer:Atomic<Bool> = Atomic(value: false)
    private var pipelineSetupFailed: Bool = false

    public static let videoMessageMaxDuration: Double = 60

    private var liveUploading: PreUploadManager?
    public init(path: String, config: VideoMessageConfig, liveUploading: PreUploadManager?) {
        self.path = path
        let url = URL(fileURLWithPath: path)
        self.url = url
        self.currentURL = url
        self.liveUploading = liveUploading
        self.config = config
        self.renderer = MediaRecorderHooks.shared.makeVideoCameraGLRenderer?()
        super.init()
        
        recorder = MediaRecorderHooks.shared.makeVideoCameraMovieRecorder?(url, self, VideoRecorderPipeline.queue.queue)
        
        renderer?.orientation = .portrait
        renderer?.mirror = true
        let decoration = self.decoration
        let deadline = CFAbsoluteTimeGetCurrent() + roundVideoDecorationBudget
        roundVideoDecorationQueue.async {
            if CFAbsoluteTimeGetCurrent() < deadline, let value = roundVideoDecoration(deadline: deadline) {
                _ = decoration.swap(value)
            }
        }
        
        if session.canSetSessionPreset(.hd1280x720) {
            session.sessionPreset = .hd1280x720
        } else {
            session.sessionPreset = .medium
        }
        

        let defAudioDevice = AVCaptureDevice.default(for: .audio)
        let defVideoDevice = AVCaptureDevice.default(for: .video)
        
        
        var videoDevices = AVCaptureDevice.devices(for: .video).filter({ $0.isConnected && !$0.isSuspended })
        var audioDevices = AVCaptureDevice.devices(for: .audio)

        if !videoDevices.isEmpty, let device = defVideoDevice {
            videoDevices.insert(device, at: 0)
        }
        if !audioDevices.isEmpty, let device = defAudioDevice {
            audioDevices.insert(device, at: 0)
        }
            
        var seenVideoDevices = Set<String>()
        videoDevices = videoDevices.filter { $0.isConnected && !$0.isSuspended && seenVideoDevices.insert($0.uniqueID).inserted }
        let options = videoDevices.map { RoundVideoCameraOption(id: $0.uniqueID, isPreferred: $0.position == .front || $0.position == .unspecified, isRear: $0.position == .back) }
        let selection = RoundVideoCameraPolicy.select(options, remembered: UserDefaults.standard.string(forKey: "RoundVideoCamera.lastDevice"), remembers: ForkMediaPreference.roundVideoRemembersCamera.isEnabled, startsWithRear: ForkMediaPreference.roundVideoStartsWithRear.isEnabled)
        let videoDevice = videoDevices.first { $0.uniqueID == selection }
        
        let audioDevice = audioDevices.first(where: { $0.isConnected && !$0.isSuspended})


        var installed = videoDevice.map { setSelectedVideoDevice($0) } ?? false
        if !installed {
            for candidate in videoDevices where candidate.uniqueID != videoDevice?.uniqueID {
                if setSelectedVideoDevice(candidate) { installed = true; break }
            }
        }
        if !installed, let fallback = AVCaptureDevice.default(for: .muxed) {
            _ = setSelectedVideoDevice(fallback)
        }
        
        let preferredMicrophone = ForkAudioPreference.forceBuiltInMic.isEnabled ? AudioInputDeviceSelection.builtInCaptureDevice(in: audioDevices) : nil
        let installedPreferredMicrophone = preferredMicrophone.map { self.setSelectedAudioDevice($0) } ?? false
        if !installedPreferredMicrophone, let audioDevice {
            _ = setSelectedAudioDevice(audioDevice)
        }
        
        videoOutput.alwaysDiscardsLateVideoFrames = false

        videoOutput.setSampleBufferDelegate(self, queue: VideoRecorderPipeline.queue.queue)
        session.addOutput(videoOutput)
        audioOutput.setSampleBufferDelegate(self, queue: VideoRecorderPipeline.queue.queue)
        session.addOutput(audioOutput)

        configureRecordingProfile()
        var captureSettings: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferIOSurfacePropertiesKey as String: [:]]
        if recordingProfile == nil {
            captureSettings[kCVPixelBufferWidthKey as String] = 500
            captureSettings[kCVPixelBufferHeightKey as String] = 500
        }
        videoOutput.videoSettings = captureSettings
        videoConnection = videoOutput.connection(with: .video)
        audioConnection = audioOutput.connection(with: .audio)
        publishCameraState()
        let center = NotificationCenter.default
        cameraObservers = [Notification.Name.AVCaptureDeviceWasConnected, Notification.Name.AVCaptureDeviceWasDisconnected].map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                VideoRecorderPipeline.queue.async { [weak self] in self?.publishCameraState() }
            }
        }

    }
    
    private func configureRecordingProfile(preservingRecordingProfile: Bool = false) {
        let wants60FPS = ForkMediaPreference.roundVideoRecordAt60FPS.isEnabled
        let maximumQuality = ForkMediaPreference.roundVideoMaximumQuality.isEnabled
        guard (wants60FPS || maximumQuality), let device = videoDevice else { return }

        func side(_ format: AVCaptureDevice.Format) -> Int {
            let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return Int(min(dimensions.width, dimensions.height))
        }
        func format(for rate: Double, side minimumSide: Int) -> AVCaptureDevice.Format? {
            return device.formats.lazy.filter { candidate in
                side(candidate) >= minimumSide && candidate.videoSupportedFrameRateRanges.contains {
                    $0.minFrameRate <= rate && rate <= $0.maxFrameRate
                }
            }.min { side($0) < side($1) }
        }
        let preferredSide = maximumQuality ? 640 : 480
        let fastFormat = wants60FPS ? (format(for: 60, side: preferredSide) ?? format(for: 60, side: 480)) : nil
        let standardFormat = format(for: 30, side: preferredSide) ?? format(for: 30, side: 480)
        let selectedFormat = fastFormat ?? standardFormat
        var selected60FPS = false
        if let selectedFormat {
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                session.beginConfiguration()
                defer { session.commitConfiguration() }
                device.activeFormat = selectedFormat
                if #available(macOS 15.0, *), selectedFormat.isAutoVideoFrameRateSupported, device.isAutoVideoFrameRateEnabled {
                    device.isAutoVideoFrameRateEnabled = false
                }
                selected60FPS = fastFormat != nil
                let duration = CMTime(value: 1, timescale: selected60FPS ? 60 : 30)
                device.activeVideoMinFrameDuration = duration
                device.activeVideoMaxFrameDuration = duration
            } catch {
                selected60FPS = false
            }
        }
        if !preservingRecordingProfile {
            recordingProfile = RoundVideoRecordingProfile(recordAt60FPS: selected60FPS, maximumQuality: maximumQuality, limitToVga: side(device.activeFormat) < 640)
            renderer?.outputSide = outputSide
        }
    }
    

    private func setSelectedAudioDevice(_ device: AVCaptureDevice) -> Bool {
        guard let selectedInput = try? AVCaptureDeviceInput(device: device) else { return false }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        if let audioDeviceInput = audioDeviceInput {
            session.removeInput(audioDeviceInput)
            self.audioDeviceInput = nil
        }
        if !device.supportsSessionPreset(session.sessionPreset) {
            session.sessionPreset = .high
        }
        guard session.canAddInput(selectedInput) else { return false }
        session.addInput(selectedInput)
        self.audioDeviceInput = selectedInput
        self.audioDevice = device
        return true
    }
    
    @discardableResult
    private func setSelectedVideoDevice(_ device: AVCaptureDevice) -> Bool {
        guard let input = try? AVCaptureDeviceInput(device: device) else { return false }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        let previous = videoDeviceInput
        if let videoDeviceInput = videoDeviceInput {
            session.removeInput(videoDeviceInput)
            self.videoDeviceInput = nil
        }
        let previousPreset = session.sessionPreset
        if !device.supportsSessionPreset(previousPreset), session.canSetSessionPreset(.high) { session.sessionPreset = .high }
        guard session.canAddInput(input) else {
            if session.canSetSessionPreset(previousPreset) { session.sessionPreset = previousPreset }
            if let previous {
                if session.canAddInput(previous) { session.addInput(previous); videoDeviceInput = previous }
                else { videoDevice = nil; status = .failed }
            }
            return false
        }
        session.addInput(input)
        videoDeviceInput = input
        videoDevice = device
        renderer?.mirror = device.position != .back
        return true
    }

    private func publishCameraState() {
        var seen = Set<String>()
        let devices = AVCaptureDevice.devices(for: .video).filter { $0.isConnected && !$0.isSuspended && seen.insert($0.uniqueID).inserted }
        let selected = videoDevice
        cameraState.set(RoundVideoCameraState(devices: devices.map { .init(id: $0.uniqueID, name: $0.localizedName) }, selected: selected?.uniqueID, canFocus: selected?.isFocusPointOfInterestSupported == true && (selected?.isFocusModeSupported(.autoFocus) == true || selected?.isFocusModeSupported(.continuousAutoFocus) == true), mirrored: selected?.position != .back))
    }

    public func selectCamera(id: String) {
        VideoRecorderPipeline.queue.async { [weak self] in
            guard let self, !self.isDiscarded, !self.isPaused, !self.finishPending, self.videoDevice?.uniqueID != id else { return }
            switch self.status {
            case .idle, .startingRecording, .recording, .madeThumbnail: break
            default: return
            }
            guard let device = AVCaptureDevice.devices(for: .video).first(where: { $0.uniqueID == id && $0.isConnected && !$0.isSuspended }) else { return }
            let switched = RoundVideoCameraPolicy.switchCamera(apply: {
                self.setSelectedVideoDevice(device)
            }, configure: {
                self.configureRecordingProfile(preservingRecordingProfile: self.recordingSourceSide != nil)
            }, refreshConnection: {
                self.videoConnection = self.videoOutput.connection(with: .video)
            })
            guard switched else { self.publishCameraState(); return }
            if ForkMediaPreference.roundVideoRemembersCamera.isEnabled { UserDefaults.standard.set(id, forKey: "RoundVideoCamera.lastDevice") }
            self.outputVideoFormatDescription = nil
            self.renderer?.reset()
            self.publishCameraState()
        }
    }

    public func focus(at point: CGPoint) {
        guard point.x.isFinite, point.y.isFinite, (0...1).contains(point.x), (0...1).contains(point.y) else { return }
        VideoRecorderPipeline.queue.async { [weak self] in
            guard let self, !self.isDiscarded, let device = self.videoDevice, device.isFocusPointOfInterestSupported else { return }
            let mode: AVCaptureDevice.FocusMode
            if device.isFocusModeSupported(.autoFocus) { mode = .autoFocus }
            else if device.isFocusModeSupported(.continuousAutoFocus) { mode = .continuousAutoFocus }
            else { return }
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                device.focusPointOfInterest = point
                device.focusMode = mode
            } catch {}
        }
    }

    public func setSoftwareZoom(_ zoom: CGFloat) {
        VideoRecorderPipeline.queue.async { [weak self] in
            guard let self, !self.isDiscarded else { return }
            self.renderer?.zoom = zoom
        }
    }
  
    
    
    
    private func setupVideoPipelineWithInputFormatDescription(_ inputFormatDescription: CMFormatDescription) {
        if let decoration = self.decoration.with({ $0 }) {
            renderer?.setDecorationWatermark(decoration.watermark, planeFrames: decoration.planeFrames, planeFrameCount: roundVideoPlaneFrameCount)
        }
        let prepared = renderer?.prepareForInput(with: inputFormatDescription, outputRetainedBufferCountHint: videoCameraRetainedBufferCount) ?? false
        self.outputVideoFormatDescription = renderer?.outputFormatDescription
        
        if !prepared || self.outputVideoFormatDescription == nil {
            self.pipelineSetupFailed = true
            self.status = .failed
            return
        }
        
        countdownReady.set(true)
        self.startRecording()
    }
    

   
    private let skip:Atomic<Int32> = Atomic(value: 0)
    
    public func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        
        
        
        let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer);
        
        if self.skip.modify({ $0 + 1 }) < 10 {
            return
        }
        
        if connection == self.videoConnection, let formatDescription = formatDescription {
            
            if self.outputVideoFormatDescription != nil {
                self.renderVideoSampleBuffer(sampleBuffer)
            } else if !pipelineSetupFailed {
                self.setupVideoPipelineWithInputFormatDescription(formatDescription)
            }
            
            
        } else if connection == self.audioConnection {
            self.outputAudioFormatDescription = formatDescription
            
            if startRecordAfterAudioBuffer.swap(false) {
                self.startRecording()
                return
            }
            
            if isPaused || !renderingEnabled {
                return
            }
            
            recorder?.appendAudioSampleBuffer(sampleBuffer)
            
            if renderingEnabled {
                lastSegmentDuration = currentSegmentDuration
                let duration = completedDuration + lastSegmentDuration
                let power = connection.audioChannels.map { Float(mappingRange(Double($0.averagePowerLevel), -60, 0, 0, 1)) }.max() ?? 0
                powerAndDuration.set(.single((power, duration)))
            }
        }
        liveUploading?.fileDidChangedSize(false)
    }
    

    
    private func renderVideoSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        var renderedPixelBuffer: CVPixelBuffer? = nil
        let timestamp: CMTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        
        if renderingEnabled, !isPaused, let sourcePixelBuffer: CVPixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) {
            let decorationStartTime = self.decorationStartTime ?? timestamp
            self.decorationStartTime = decorationStartTime
            let decorationTime = CMTimeGetSeconds(CMTimeSubtract(timestamp, decorationStartTime))
            renderer?.decorationFrame = decorationTime.isFinite ? Int(max(0, decorationTime) * 30) : 0

            renderedPixelBuffer = renderer?.renderPixelBuffer(sourcePixelBuffer)
            
        }
        if let renderedPixelBuffer = renderedPixelBuffer {
            if thumbnail == nil {
                if let thumb = pixelBufferCGImage(renderedPixelBuffer) {
                    status = .madeThumbnail(thumb)
                    thumbnail = thumb
                }
            }
            recorder?.appendVideoPixelBuffer(renderedPixelBuffer, withPresentationTime: timestamp)
        }
        
    }

    private func pixelBufferCGImage(_ imageBuffer: CVPixelBuffer) -> CGImage? {
        CVPixelBufferLockBaseAddress(imageBuffer, CVPixelBufferLockFlags.readOnly)
        let baseAddress = CVPixelBufferGetBaseAddress(imageBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(imageBuffer)
        let width = CVPixelBufferGetWidth(imageBuffer)
        let height = CVPixelBufferGetHeight(imageBuffer)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        var bitmapInfo: UInt32 = CGBitmapInfo.byteOrder32Little.rawValue
        bitmapInfo |= CGImageAlphaInfo.premultipliedFirst.rawValue & CGBitmapInfo.alphaInfoMask.rawValue
        let context = CGContext(data: baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bytesPerRow, space: colorSpace, bitmapInfo: bitmapInfo)
        let quartzImage = context?.makeImage()
        CVPixelBufferUnlockBaseAddress(imageBuffer, CVPixelBufferLockFlags.readOnly)
        return quartzImage
    }
    



    private func startRecording() {
        
        if renderingEnabled || waitsForCountdown || outputVideoFormatDescription == nil {
            return
        }

        if outputAudioFormatDescription == nil {
            _ = startRecordAfterAudioBuffer.swap(true)
            return
        }

        renderingEnabled = true
        status = .recording

        configureRecorderTracks()
    }
    
    private func configureRecorderTracks() {
        if recordingSourceSide == nil {
            guard let format = outputVideoFormatDescription else { pipelineSetupFailed = true; status = .failed; return }
            let dimensions = CMVideoFormatDescriptionGetDimensions(format)
            guard dimensions.width > 0, dimensions.width == dimensions.height else { pipelineSetupFailed = true; status = .failed; return }
            recordingSourceSide = Int(dimensions.width)
            renderer?.outputSide = Int(dimensions.width)
        }
        let audioSettings = MediaRecorderHooks.shared.videoMessageAudioSettings?(recordingProfile?.audioBitrateKbps ?? Int32(config.audioBitrate))
        recorder?.addAudioTrack(withSourceFormatDescription: outputAudioFormatDescription, settings: audioSettings)
        let size = CGSize(width: outputSide, height: outputSide)
        let videoSettings = MediaRecorderHooks.shared.videoMessageVideoSettings?(size, recordingProfile?.videoBitrateKbps ?? Int32(config.videoBitrate))
        recorder?.addVideoTrack(withSourceFormatDescription: outputVideoFormatDescription, transform: CGAffineTransform.identity, settings: videoSettings)
        
        recorderPreparing = true
        finishAfterPrepare = false
        recorder?.prepareToRecord()
    }
    
    private func finishSegment() {
        finishPending = true
        if recorderPreparing {
            finishAfterPrepare = true
        } else {
            recorder?.finishRecording()
        }
    }

    public func pause() {
        VideoRecorderPipeline.queue.async {
            guard !self.isPaused, self.renderingEnabled, !(self.recorderPreparing && self.segments.isEmpty) else {
                return
            }
            self.lastSegmentDuration = self.currentSegmentDuration
            self.isPaused = true
            self.renderingEnabled = false
            self.finishSegment()
        }
    }
    
    public func resume() {
        VideoRecorderPipeline.queue.async {
            guard self.isPaused, !self.finishPending else {
                return
            }
            self.clearComposedURL()
            self.liveUploading = nil
            
            let next = temporaryMediaPath("video_message_part", "mp4")
            self.derivedFiles.append(next)
            let nextURL = URL(fileURLWithPath: next)
            self.currentURL = nextURL
            self.recorder = MediaRecorderHooks.shared.makeVideoCameraMovieRecorder?(nextURL, self, VideoRecorderPipeline.queue.queue)
            self.configureRecorderTracks()
            
            self.isPaused = false
            self.renderingEnabled = true
            self.status = .recording
        }
    }
    
    private func finishWithComposedResult() {
        self.composedRecording { [weak self] result in
            guard let self, !self.isDiscarded, case .stoppingRecording = self.status else { return }
            guard let (path, duration) = result, let resultDuration = Int(exactly: ceil(duration)), resultDuration > 0 else {
                self.status = .failed
                return
            }
            self.resultDuration = resultDuration
            let isOriginalFile = self.segments == [self.url]
            if isOriginalFile {
                self.liveUploading?.fileDidChangedSize(true)
            }
            if !self.isDiscarded {
                self.sentPath = path
            }
            self.status = .finishRecording(path: path, duration: self.resultDuration, id: isOriginalFile ? self.liveUploading?.id : nil, thumb: self.thumbnail)
        }
    }

    private func removeUnlessSent(_ path: String) {
        guard path != self.sentPath else {
            return
        }
        removeFile(at: path)
    }

    private func clearComposedURL() {
        compositionRequestId = UUID()
        composeDisposable.set(nil)
        if let composedFile = self.composedFile {
            removeUnlessSent(composedFile)
            self.composedFile = nil
        }
    }

    private func removeSegmentFiles() {
        clearComposedURL()
        for derived in derivedFiles {
            removeUnlessSent(derived)
        }
        derivedFiles = []
    }

    private func removeAllFiles() {
        removeSegmentFiles()
        removeUnlessSent(self.path)
    }
    
    public func applyTrim(_ range: Range<Double>) -> Signal<Bool, NoError> {
        return Signal { subscriber in
            let exportDisposable = MetaDisposable()
            let cancelled = Atomic(value: false)
            VideoRecorderPipeline.queue.async {
                guard !cancelled.with({ $0 }), !self.isDiscarded, self.isPaused else {
                    subscriber.putNext(false)
                    subscriber.putCompletion()
                    return
                }
                self.composedRecording { [weak self] result in
                    guard let self else {
                        subscriber.putNext(false)
                        subscriber.putCompletion()
                        return
                    }
                    guard let (path, _) = result else {
                        subscriber.putNext(false)
                        subscriber.putCompletion()
                        return
                    }
                    guard !cancelled.with({ $0 }), !self.isDiscarded, self.isPaused else {
                        subscriber.putNext(false)
                        subscriber.putCompletion()
                        return
                    }
                    exportDisposable.set(exportTrimmedVideo(path: path, range: range).start(next: { output in
                        VideoRecorderPipeline.queue.async {
                            guard !cancelled.with({ $0 }), !self.isDiscarded, self.isPaused else {
                                output?.discard()
                                subscriber.putNext(false)
                                subscriber.putCompletion()
                                return
                            }
                            if let output, let outputPath = output.takePath() {
                                self.removeSegmentFiles()
                                self.derivedFiles.append(outputPath)
                                self.segments = [URL(fileURLWithPath: outputPath)]
                                self.completedDuration = output.duration
                                self.lastSegmentDuration = 0
                                self.liveUploading = nil
                                self.status = .paused(info: ChatRecordingPreviewData(path: outputPath, duration: self.completedDuration, waveform: nil, thumb: self.thumbnail))
                                subscriber.putNext(true)
                            } else {
                                subscriber.putNext(false)
                            }
                            subscriber.putCompletion()
                        }
                    }))
                }
            }
            return ActionDisposable {
                _ = cancelled.swap(true)
                exportDisposable.dispose()
            }
        }
    }
    
    private func composedRecording(_ completion: @escaping ((String, Double)?) -> Void) {
        let requestId = UUID()
        self.compositionRequestId = requestId
        self.composeDisposable.set(nil)
        let segments = self.segments
        guard !self.isDiscarded, !segments.isEmpty else {
            completion(nil)
            return
        }
        if segments.count == 1, let single = segments.first {
            guard let duration = recordingVideoDuration(AVURLAsset(url: single)) else {
                completion(nil)
                return
            }
            completion((single.path, duration))
            return
        }
        guard let composition = recordingVideoComposition(segments) else {
            completion(nil)
            return
        }
        let request = MetaDisposable()
        composeDisposable.set(request)
        request.set((passthroughExport(asset: composition, name: "video_message_joined") |> then(.single(nil)) |> take(1)).start(next: { [weak self] output in
            VideoRecorderPipeline.queue.async {
                guard let self else {
                    output?.discard()
                    return
                }
                guard self.compositionRequestId == requestId else {
                    output?.discard()
                    return
                }
                guard !self.isDiscarded, self.segments == segments else {
                    output?.discard()
                    completion(nil)
                    return
                }
                guard let output, output.duration.isFinite, output.duration > 0,
                    Int(exactly: ceil(output.duration)) != nil, let outputPath = output.takePath() else {
                    output?.discard()
                    completion(nil)
                    return
                }
                self.clearComposedURL()
                self.composedFile = outputPath
                completion((outputPath, output.duration))
            }
        }))
    }


    
    deinit {
        for observer in cameraObservers { NotificationCenter.default.removeObserver(observer) }
        VideoRecorderPipeline.queue.sync {
            stopCapture()
            removeAllFiles()
        }
        composeDisposable.dispose()
    }

    
    public func stop() {
        VideoRecorderPipeline.queue.async {
            switch self.status {
            case .stoppingRecording, .finishRecording, .stopped, .failed:
                return
            default:
                break
            }
            self.status = .stoppingRecording
            self.videoOutput.setSampleBufferDelegate(nil, queue: nil)
            self.audioOutput.setSampleBufferDelegate(nil, queue: nil)
            if self.finishPending {
                return
            }
            if self.isPaused {
                if self.completedDuration >= 0.5 {
                    self.finishWithComposedResult()
                } else {
                    self.dispose()
                }
                return
            }
            
            self.lastSegmentDuration = self.currentSegmentDuration
            if self.completedDuration + self.lastSegmentDuration >= 0.5 {
                self.finishSegment()
            } else {
                self.dispose()
            }
        }
    }
    
    public func stopCapture() {
        VideoRecorderPipeline.queue.async {
            self.waitsForCountdown = false
            self.session.stopRunning()
        }
    }
    
    public func dispose() {
        VideoRecorderPipeline.queue.async {
            self.isDiscarded = true
            self.sentPath = nil
            if case .finishRecording = self.status {
                return
            }
            self.status = .stopped(thumb: self.thumbnail)
            self.lastSegmentDuration = self.currentSegmentDuration
            self.resultDuration = Int(ceil(self.completedDuration + self.lastSegmentDuration))
        }
    }
  
    
    public func start() {
        start(waitForCountdown: false)
    }

    public func start(waitForCountdown: Bool) {
        VideoRecorderPipeline.queue.async {
            self.waitsForCountdown = waitForCountdown
            self.status = .startingRecording
            self.session.startRunning()
        }
    }

    public func completeCountdown() {
        VideoRecorderPipeline.queue.async {
            guard self.waitsForCountdown, case .startingRecording = self.status else { return }
            self.waitsForCountdown = false
            self.startRecording()
        }
    }
}
