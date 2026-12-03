import Foundation

let key = "outgoingPhotoQuality"
guard let field = DocumentSettingsBackupField(rawValue: key) else { fatalError("Missing iOS key") }
for quality in 0...2 {
    let data = try DocumentSettingsBackup.exportData([field: .integer(quality)], version: "1", build: "1")
    guard let normalized = DocumentSettingsBackupParser.parse(data) else { fatalError("Parser rejected backup") }
    let parsed = try JSONDecoder().decode(DocumentSettingsBackup.self, from: normalized)
    precondition(parsed.settings[key] == .integer(quality) && parsed.invalid.isEmpty)
}
let macField = DocumentSettingsBackupField.macOutgoingPhotoQualityState
for state in 0...8 {
    let data = try DocumentSettingsBackup.exportData([field: .integer(2), macField: .integer(state)], version: "1", build: "1")
    guard let normalized = DocumentSettingsBackupParser.parse(data) else { fatalError("Parser rejected macOS backup") }
    let parsed = try JSONDecoder().decode(DocumentSettingsBackup.self, from: normalized)
    precondition(parsed.settings[macField.rawValue] == .integer(state))
}
for state in [-1, 9] {
    precondition(!macField.accepts(.integer(state)))
}
let preview = settingsBackupPreviewFields([.outgoingPhotoQuality, .macOutgoingPhotoQualityState, .confirmVoiceSend])
precondition(preview == [.confirmVoiceSend, .outgoingPhotoQuality])
precondition(settingsBackupPreviewFields([.macOutgoingPhotoQualityState]) == [.outgoingPhotoQuality])
precondition(settingsBackupPreviewFields([]).isEmpty)
for value in [DocumentSettingsBackupValue.integer(-1), .integer(3), .text("1"), .flag(true)] {
    precondition(!field.accepts(value))
}
print("Outgoing photo quality backup passed")
