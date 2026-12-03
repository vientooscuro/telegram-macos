func applyPhotoPreviewTransition<T>(currentRevision: Int, transitionRevision: Int, apply: () -> T) -> T? {
    guard currentRevision == transitionRevision else { return nil }
    return apply()
}
