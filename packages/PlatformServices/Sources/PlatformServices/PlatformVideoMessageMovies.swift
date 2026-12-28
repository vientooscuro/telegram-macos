import Foundation

public struct PlatformVideoMessageDecoration {
    public let watermark: PlatformImage
    public let planeFrames: PlatformImage
    public let planeFrameCount: Int

    public init(watermark: PlatformImage, planeFrames: PlatformImage, planeFrameCount: Int) {
        (self.watermark, self.planeFrames, self.planeFrameCount) = (watermark, planeFrames, planeFrameCount)
    }
}

public enum PlatformVideoMessageEvent: Equatable {
    case ready, prepared
    case thumbnail(PlatformImage)
    case level(Float, seconds: Double)
    case ended(seconds: Double)
    case failed(PlatformCameraFailure)
}

public protocol PlatformVideoMessageCapture: AnyObject {
    var side: Int { get }
    var preview: AnyObject { get }
    var cameraID: String? { get }
    func configure(camera: String?, microphone: String?, side: Int?, frameRate: Int32?)
    func selectCamera(_ id: String) -> Bool
    func focus(at point: CGPoint)
    func zoom(to factor: CGFloat)
    func start()
    func begin(_ path: String)
    func end()
    func stop()
}

public extension PlatformVideoMessageCapture {
    var cameraID: String? { nil }
    func configure(camera: String?, microphone: String?, side: Int?, frameRate: Int32?) {}
    func selectCamera(_ id: String) -> Bool { false }
    func focus(at point: CGPoint) {}
    func zoom(to factor: CGFloat) {}
}

public protocol PlatformVideoMessageMovies: AnyObject {
    func capture(videoKilobits: Int, audioKilobits: Int, on queue: DispatchQueue, decoration: @escaping () -> PlatformVideoMessageDecoration?, notify: @escaping (PlatformVideoMessageEvent) -> Void) -> PlatformVideoMessageCapture
    func join(_ paths: [String], range: Range<Double>?, to path: String, completion: @escaping (Double?) -> Void) -> PlatformObservation
}
