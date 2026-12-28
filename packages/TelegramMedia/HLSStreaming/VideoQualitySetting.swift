import Foundation; import PlatformServices
import InAppSettings

private let kVideoQuality = "kVideoQuality"


extension UniversalVideoContentVideoQuality {
    public init?(rawValue: Int) {
        switch rawValue {
        case -1: // Use -1 to represent auto
            self = .auto
        case -2:
            self = .highest
        case -3:
            self = .lowest
        case let quality where quality >= 0:
            self = .quality(quality)
        default:
            return nil
        }
    }
    
    public var rawValue: Int {
        switch self {
        case .auto:
            return -1 // Use -1 to represent auto
        case .quality(let value):
            return value
        case .highest:
            return -2
        case .lowest:
            return -3
        }
    }
}

extension FastSettings {
    public static var videoQuality: UniversalVideoContentVideoQuality {
        get {
            let rawValue = UserDefaults.settings.object(forKey: kVideoQuality) as? Int
            return rawValue.flatMap(UniversalVideoContentVideoQuality.init(rawValue:)) ?? .auto
        }
        set {
            UserDefaults.settings.set(newValue.rawValue, forKey: kVideoQuality)
        }
    }
}
