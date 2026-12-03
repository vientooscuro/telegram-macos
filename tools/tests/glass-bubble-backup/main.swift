import Foundation

let fields: [DocumentSettingsBackupField] = [.glassBubbleTint, .glassBubbleRimTop, .glassBubbleRimSides, .glassBubbleRimBottom]
for field in fields {
    for value in [0, 25, 50, 75, 100] {
        precondition(field.accepts(.integer(value)))
        let bytes = try DocumentSettingsBackup.exportData([field: .integer(value)], version: "1", build: "1")
        guard let normalized = DocumentSettingsBackupParser.parse(bytes) else { fatalError("Parser rejected backup") }
        let parsed = try JSONDecoder().decode(DocumentSettingsBackup.self, from: normalized)
        precondition(parsed.settings[field.rawValue] == .integer(value) && parsed.invalid.isEmpty)
    }
    precondition(!field.accepts(.integer(-1)) && !field.accepts(.integer(101)) && !field.accepts(.flag(true)))
}
precondition(DocumentSettingsBackupField.glassBubbles.accepts(.flag(true)))
precondition(!DocumentSettingsBackupField.glassBubbles.accepts(.integer(1)))
print("Glass bubble backup passed")
