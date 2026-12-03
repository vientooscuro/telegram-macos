import Foundation

enum OutgoingPhotoQualityMigration {
    private static let levelKey = "outgoingPhotoQuality"
    private static let hdKey = "kPhotoSize"
    private static let markerKey = "outgoingPhotoQualityMigrated"

    static func migrate(source: UserDefaults, destination: UserDefaults) {
        guard !destination.bool(forKey: markerKey) else { return }
        if destination.object(forKey: levelKey) == nil && destination.object(forKey: hdKey) == nil {
            for key in [levelKey, hdKey] {
                if let value = source.object(forKey: key) {
                    destination.set(value, forKey: key)
                }
            }
        }
        markCompleted(in: destination)
    }

    static func markCompleted(in defaults: UserDefaults) {
        defaults.set(true, forKey: markerKey)
    }
}

public struct OutgoingPhotoQualityState {
    public let level: Int?
    public let hd: Bool
    public let legacyPhotoSettingPresent: Bool

    public init(level: Int?, hd: Bool, legacyPhotoSettingPresent: Bool = false) {
        self.level = level.map { min(2, max(0, $0)) }
        self.hd = hd
        self.legacyPhotoSettingPresent = hd || legacyPhotoSettingPresent
    }

    public init?(backupValue: Int) {
        guard (0...8).contains(backupValue) else { return nil }
        hd = backupValue < 8 && backupValue % 2 == 1
        level = backupValue < 2 || backupValue == 8 ? nil : (backupValue - 2) / 2
        legacyPhotoSettingPresent = backupValue == 1 || backupValue == 8
    }

    public var backupValue: Int {
        if level == nil && !hd && legacyPhotoSettingPresent { return 8 }
        return (level.map { 2 + $0 * 2 } ?? 0) + (hd ? 1 : 0)
    }

    public func selecting(level: Int) -> OutgoingPhotoQualityState {
        OutgoingPhotoQualityState(level: level, hd: false)
    }
}

public struct OutgoingPhotoQualityPolicy {
    public let dimension: Double
    public let jpegQuality: Double

    public static func resolve(level: Int?, hd: Bool, thermallyStressed: Bool, shareExtension: Bool = false) -> OutgoingPhotoQualityPolicy {
        guard let level else {
            if shareExtension {
                return OutgoingPhotoQualityPolicy(dimension: 1280, jpegQuality: 0.83)
            }
            return OutgoingPhotoQualityPolicy(dimension: hd ? 2560 : 1280, jpegQuality: 0.75)
        }
        if thermallyStressed {
            return OutgoingPhotoQualityPolicy(dimension: 1280, jpegQuality: 0.6)
        }
        if hd || level >= 2 {
            return OutgoingPhotoQualityPolicy(dimension: 1920, jpegQuality: 0.85)
        }
        if level >= 1 {
            return OutgoingPhotoQualityPolicy(dimension: 1920, jpegQuality: 0.75)
        }
        return OutgoingPhotoQualityPolicy(dimension: 1280, jpegQuality: 0.6)
    }
}
