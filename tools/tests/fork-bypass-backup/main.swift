import DocumentXPC
import Foundation
let key = "bypassDownloadRestrictions"
let field = DocumentSettingsBackupField(rawValue: key)!
for enabled in [false, true] {
    precondition(field.accepts(.flag(enabled)))
    let exported = try DocumentSettingsBackup.exportData([field: .flag(enabled)], version: "1", build: "1")
    let normalized = DocumentSettingsBackupParser.parse(exported)!
    let backup = try JSONDecoder().decode(DocumentSettingsBackup.self, from: normalized)
    precondition(backup.settings[key] == .flag(enabled))
}
precondition(!field.accepts(.text("true")))
print("fork bypass backup tests passed")
