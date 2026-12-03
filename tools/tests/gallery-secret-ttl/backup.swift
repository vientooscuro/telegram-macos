import Foundation

let key = "expireTtlButton"
guard let field = DocumentSettingsBackupField(rawValue: key) else { fatalError("Missing backup key") }
guard field.accepts(.flag(true)), field.accepts(.flag(false)), !field.accepts(.text("true")) else { fatalError("Unexpected backup type") }
let data = try DocumentSettingsBackup.exportData([field: .flag(false)], version: "1", build: "1")
guard let normalized = DocumentSettingsBackupParser.parse(data) else { fatalError("Parser rejected backup") }
let parsed = try JSONDecoder().decode(DocumentSettingsBackup.self, from: normalized)
guard parsed.settings[key] == .flag(false), parsed.invalid.isEmpty else { fatalError("Backup round-trip failed") }
print("secret TTL backup passed")
