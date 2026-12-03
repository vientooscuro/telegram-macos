enum MessageTranslatePolicy {
    static func canTranslate(text: String, isSecret: Bool) -> Bool {
        !text.isEmpty && !isSecret
    }

    static func titles(isTranscription: Bool, message: (String, String), transcription: (String, String)) -> (String, String) {
        isTranscription ? transcription : message
    }
}
