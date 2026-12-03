enum TranslateEntireChatDispatch {
    static func perform(target: String, languageCallback: ((String) -> Void)?, legacyCallback: (() -> Void)?) {
        if let languageCallback {
            languageCallback(target)
        } else {
            legacyCallback?()
        }
    }
}
