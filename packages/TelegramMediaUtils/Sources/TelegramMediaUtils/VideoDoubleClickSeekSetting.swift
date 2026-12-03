import Foundation

public enum VideoDoubleClickSeekSetting {
    public static let intervals = [0, 5, 10, 15, 30]
    private static let key = "GalleryDoubleClickSeekSeconds"

    public static var seconds: Int {
        get {
            guard let value = UserDefaults.standard.object(forKey: key) as? Int, intervals.contains(value) else { return 15 }
            return value
        }
        set {
            guard intervals.contains(newValue) else { return }
            UserDefaults.standard.set(newValue, forKey: key)
        }
    }
}
