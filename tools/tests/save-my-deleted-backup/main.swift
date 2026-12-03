import Foundation
import DocumentXPC

let key = "saveMyDeletedMessages"
guard let field = DocumentSettingsBackupField(rawValue: key) else { fatalError("Missing iOS backup key") }
guard field.accepts(.flag(true)), field.accepts(.flag(false)), !field.accepts(.text("true")) else { fatalError("Invalid backup value type") }
let data = try DocumentSettingsBackup.exportData([field: .flag(true)], version: "1", build: "1")
let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any]
let settings = envelope?["settings"] as? [String: Any]
guard settings?[key] as? Bool == true else { fatalError("Exported backup value differs") }
print("Save-my-deleted backup checks passed")

guard let normalized = DocumentSettingsBackupParser.parse(data) else { fatalError("Parser rejected backup") }
let parsed = try JSONDecoder().decode(DocumentSettingsBackup.self, from: normalized)
guard parsed.settings[key] == .flag(true), parsed.invalid.isEmpty else { fatalError("Parser lost the setting") }
let invalidData = try JSONSerialization.data(withJSONObject: ["app": DocumentSettingsBackup.application, "settings": [key: "true"]])
guard let invalidNormalized = DocumentSettingsBackupParser.parse(invalidData) else { fatalError("Parser rejected invalid test input") }
let invalid = try JSONDecoder().decode(DocumentSettingsBackup.self, from: invalidNormalized)
guard invalid.invalid == [key], invalid.settings[key] == nil else { fatalError("Parser accepted invalid setting type") }
print("Save-my-deleted backup parser checks passed")
