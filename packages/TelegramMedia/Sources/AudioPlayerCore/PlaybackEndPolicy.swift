enum CompletedPlaybackKind {
    case voice
    case roundVideo
    case other
}

func shouldStopAfterPlayback(isVoicePlayer: Bool, kind: CompletedPlaybackKind, stopAfterVoice: Bool, stopAfterRoundVideo: Bool) -> Bool {
    guard isVoicePlayer else { return false }
    switch kind {
    case .voice: return stopAfterVoice
    case .roundVideo: return stopAfterRoundVideo
    case .other: return false
    }
}
