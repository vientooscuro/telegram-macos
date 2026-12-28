import Foundation
import PlatformServices

public enum VideoDoubleClickSeekSetting {
    public static let intervals = [0, 5, 10, 15, 30]
    private static let key = "GalleryDoubleClickSeekSeconds"

    public static var seconds: Int {
        get {
            guard let value = UserDefaults.settings.object(forKey: key) as? Int, intervals.contains(value) else { return 15 }
            return value
        }
        set {
            guard intervals.contains(newValue) else { return }
            UserDefaults.settings.set(newValue, forKey: key)
        }
    }
}
