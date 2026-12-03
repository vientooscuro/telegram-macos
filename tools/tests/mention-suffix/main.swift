import Foundation

for addComma in [false, true] {
    for isBot in [false, true] {
        let suffix = MentionSuffixPolicy.suffix(addComma: addComma, isBot: isBot)
        precondition(suffix == (addComma && !isBot ? ", " : " "))
        let name = "👩🏽‍💻 Аня"
        let start = 7
        let upper = start + (name + suffix).utf16.count
        let range = MentionSuffixPolicy.entityRange(inserted: start..<upper, suffix: suffix)
        precondition(range == start..<(start + name.utf16.count))
    }
}
print("mention suffix policy passed")
