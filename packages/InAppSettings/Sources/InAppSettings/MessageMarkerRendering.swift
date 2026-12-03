import Foundation

public enum MessageMarkerRendering {
    public static func deleted(_ marker: String) -> String {
        marker.isEmpty ? "🧹" : marker
    }

    public static func edited(_ marker: String, fallback: String, primary: String?, deleted: Bool) -> String? {
        guard !deleted else { return nil }
        return primary ?? (marker.isEmpty ? fallback : marker)
    }

    public static func primaryTimestamp(label: String, time: String, deleted: Bool) -> String {
        deleted ? label + " " + time : time
    }
}
