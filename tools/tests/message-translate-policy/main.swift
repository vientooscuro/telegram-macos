import Foundation

func expect(_ result: Bool, _ description: String) {
    precondition(result, description)
}
expect(MessageTranslatePolicy.canTranslate(text: "привет", isSecret: false), "ordinary text")
expect(MessageTranslatePolicy.canTranslate(text: " ", isSecret: false), "nonempty whitespace")
expect(!MessageTranslatePolicy.canTranslate(text: "", isSecret: false), "empty")
expect(!MessageTranslatePolicy.canTranslate(text: "secret", isSecret: true), "secret")
let regular = MessageTranslatePolicy.titles(isTranscription: false, message: ("Translate", "Choose language"), transcription: ("Translate transcription", "Choose transcription language"))
let transcription = MessageTranslatePolicy.titles(isTranscription: true, message: ("Translate", "Choose language"), transcription: ("Translate transcription", "Choose transcription language"))
expect(regular.0 == "Translate" && regular.1 == "Choose language", "caption actions")
expect(transcription.0 == "Translate transcription" && transcription.1 == "Choose transcription language", "mixed caption and transcription actions must remain distinguishable")
print("message translation policy passed")
