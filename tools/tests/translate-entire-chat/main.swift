import Foundation

var currentTarget = "en"
var chosen: [String] = []
var legacyCount = 0
currentTarget = "fr"
TranslateEntireChatDispatch.perform(target: currentTarget, languageCallback: { chosen.append($0) }, legacyCallback: { legacyCount += 1 })
precondition(chosen == ["fr"] && legacyCount == 0)
currentTarget = "uk"
TranslateEntireChatDispatch.perform(target: currentTarget, languageCallback: nil, legacyCallback: { legacyCount += 1 })
precondition(legacyCount == 1)
print("translate entire chat dispatch passed")
