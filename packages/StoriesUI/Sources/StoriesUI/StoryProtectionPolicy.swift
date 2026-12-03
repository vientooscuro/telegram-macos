enum StoryProtectionPolicy {
    static func offersSave(restricted: Bool, live: Bool, bypass: Bool) -> Bool {
        return !live && (!restricted || bypass)
    }

    static func permitsSave(premium: Bool, bypass: Bool) -> Bool {
        return premium || bypass
    }

    static func preventsCapture(restricted: Bool, own: Bool, bypass: Bool) -> Bool {
        return restricted && !own && !bypass
    }
}
