import Foundation

let values: [DocumentSettingsBackupField: DocumentSettingsBackupValue] = [.deletedMessageMark: .text("🧹"), .editedMessageMark: .text("longer than eight")]
let data = try DocumentSettingsBackup.exportData(values, version: "1", build: "1")
guard let normalized = DocumentSettingsBackupParser.parse(data) else { fatalError("Backup parser rejected values") }
let parsed = try JSONDecoder().decode(DocumentSettingsBackup.self, from: normalized)
precondition(parsed.settings["deletedMessageMark"] == .text("🧹"))
precondition(parsed.settings["editedMessageMark"] == .text("longer than eight"))
let bad = try JSONSerialization.data(withJSONObject: ["app": "BananaGram", "settings": ["deletedMessageMark": true, "editedMessageMark": 1]])
guard let normalizedBad = DocumentSettingsBackupParser.parse(bad) else { fatalError("Backup parser rejected invalid input") }
let invalid = try JSONDecoder().decode(DocumentSettingsBackup.self, from: normalizedBad)
precondition(invalid.invalid == ["deletedMessageMark", "editedMessageMark"])
print("Message marker backup checks passed")
