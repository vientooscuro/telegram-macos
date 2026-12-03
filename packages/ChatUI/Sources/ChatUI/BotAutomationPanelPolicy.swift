enum BotAutomationPanelPolicy {
    enum Panel {
        case none
        case ad
        case manager
    }

    static func fourthPanel(hasManager: Bool, hasAd: Bool, hidden: Bool, preview: Bool) -> Panel {
        if hasAd {
            return .ad
        }
        return hasManager && !hidden && !preview ? .manager : .none
    }
}
