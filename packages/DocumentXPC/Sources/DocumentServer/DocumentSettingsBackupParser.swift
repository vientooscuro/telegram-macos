import CoreFoundation
import DocumentXPC
import Foundation

enum DocumentSettingsBackupParser {
    static func parse(_ data: Data) -> Data? {
        guard !data.isEmpty, data.count <= DocumentSettingsBackup.maximumInputBytes,
              let file = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              file["app"] as? String == DocumentSettingsBackup.application,
              let settings = file["settings"] as? [String: Any],
              settings.count <= DocumentSettingsBackup.maximumFieldCount else { return nil }

        var supported: [String: DocumentSettingsBackupValue] = [:]
        var unsupported: [String] = []
        var invalid: [String] = []
        var unlistedCount = 0
        for (key, raw) in settings where !DocumentSettingsBackup.excludedKeys.contains(key) {
            guard let field = DocumentSettingsBackupField(rawValue: key) else {
                if DocumentSettingsBackup.isDisplayableKey(key) {
                    unsupported.append(key)
                } else {
                    unlistedCount += 1
                }
                continue
            }
            guard let value = value(raw), field.accepts(value) else {
                invalid.append(key)
                continue
            }
            supported[key] = value
        }
        let result = DocumentSettingsBackup(settings: supported, unsupported: unsupported.sorted(), invalid: invalid.sorted(), unlistedCount: unlistedCount)
        guard result.isValid, let encoded = try? JSONEncoder().encode(result), encoded.count <= DocumentSettingsBackup.maximumReplyBytes else { return nil }
        return encoded
    }

    private static func value(_ raw: Any) -> DocumentSettingsBackupValue? {
        if let number = raw as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return .flag(number.boolValue) }
            return Int(number.stringValue).map(DocumentSettingsBackupValue.integer)
        }
        if let text = raw as? String { return .text(text) }
        if let items = raw as? [String] { return .items(items) }
        return nil
    }
}
