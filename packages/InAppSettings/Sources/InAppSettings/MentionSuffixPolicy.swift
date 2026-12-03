public enum MentionSuffixPolicy {
    public static func suffix(addComma: Bool, isBot: Bool) -> String {
        addComma && !isBot ? ", " : " "
    }

    public static func entityRange(inserted: Range<Int>, suffix: String) -> Range<Int> {
        inserted.lowerBound..<max(inserted.lowerBound, inserted.upperBound - suffix.utf16.count)
    }
}
