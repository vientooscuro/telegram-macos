import Foundation

for hidden in [false, true] {
    for preview in [false, true] {
        for hasManager in [false, true] {
            for hasAd in [false, true] {
                let actual = BotAutomationPanelPolicy.fourthPanel(hasManager: hasManager, hasAd: hasAd, hidden: hidden, preview: preview)
                let expected: BotAutomationPanelPolicy.Panel = hasAd ? .ad : (hasManager && !hidden && !preview ? .manager : .none)
                precondition(actual == expected)
            }
        }
    }
}
print("bot automation panel policy passed")
