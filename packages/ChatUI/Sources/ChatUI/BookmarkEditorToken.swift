struct BookmarkEditorToken: Equatable {
    let navigation: BookmarkNavigationToken
    let revision: UInt64

    var value: String { "\(navigation.value)|\(revision)" }

    init(navigation: BookmarkNavigationToken, revision: UInt64) {
        self.navigation = navigation
        self.revision = revision
    }

    init?(_ value: String) {
        guard let separator = value.lastIndex(of: "|"),
              let navigation = BookmarkNavigationToken(String(value[..<separator])),
              let revision = UInt64(value[value.index(after: separator)...]) else { return nil }
        self.init(navigation: navigation, revision: revision)
    }

    func isCurrent(navigation: BookmarkNavigationToken, revision: UInt64) -> Bool {
        return self.navigation == navigation && self.revision == revision
    }
}
