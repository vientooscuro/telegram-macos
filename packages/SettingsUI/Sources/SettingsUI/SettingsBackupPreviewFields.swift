import DocumentXPC

func settingsBackupPreviewFields(_ fields: [DocumentSettingsBackupField]) -> [DocumentSettingsBackupField] {
    let normalized = fields.map { $0 == .macOutgoingPhotoQualityState ? .outgoingPhotoQuality : $0 }
    return Set(normalized).sorted { $0.rawValue < $1.rawValue }
}
