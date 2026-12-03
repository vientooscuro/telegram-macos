import Foundation

let key = "channelBottomDiscuss"
guard let field = DocumentSettingsBackupField(rawValue: key) else { fatalError("Missing backup key") }
guard field.accepts(.flag(true)), field.accepts(.flag(false)), !field.accepts(.text("true")) else { fatalError("Unexpected backup type") }
let data = try DocumentSettingsBackup.exportData([field: .flag(true)], version: "1", build: "1")
guard let normalized = DocumentSettingsBackupParser.parse(data) else { fatalError("Parser rejected backup") }
let parsed = try JSONDecoder().decode(DocumentSettingsBackup.self, from: normalized)
guard parsed.settings[key] == .flag(true), parsed.invalid.isEmpty else { fatalError("Backup round-trip failed") }
print("channel discussion backup passed")
