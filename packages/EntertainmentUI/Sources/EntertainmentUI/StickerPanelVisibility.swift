enum StickerPanelVisibility {
    static func showsFeatured(onlyAdded: Bool, hasItems: Bool, isLoaded: Bool) -> Bool {
        return !onlyAdded && (hasItems || !isLoaded)
    }

    static func showsGroupPack(onlyAdded: Bool, isCommon: Bool) -> Bool {
        return !onlyAdded || !isCommon
    }
}
