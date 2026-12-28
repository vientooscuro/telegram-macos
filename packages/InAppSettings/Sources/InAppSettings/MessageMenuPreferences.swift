import Foundation
import PlatformServices
import SwiftSignalKit

public enum MessageMenuAction: String, CaseIterable {
    case reply
    case copy
    case translate
    case saveMedia
    case saveToFiles
    case saveStickerToPhotos
    case viewReplies
    case edit
    case editHistory
    case pin
    case copyLink
    case saveGif
    case forward
    case mediaInfo
    case saveToSavedMessages
    case bookmarks
    case selectFromAuthor
    case repeatMessage
    case summarize
    case messageJson
    case report
    case statistics
    case delete
    case select

    public var isMovable: Bool { self != .select }
}

public struct MessageMenuPreferences: Equatable {
    public private(set) var hidden: Set<MessageMenuAction>
    public private(set) var order: [MessageMenuAction]
    public private(set) var showsMediaInfo: Bool
    public private(set) var showsMessageJSON: Bool
    public private(set) var showsSaveToSavedMessages: Bool
    public private(set) var showsSelectFromAuthor: Bool
    public private(set) var showsRepeatMessage: Bool

    private static let key = "ForkMessageMenuPreferences.v1"
    private static let value = ValuePromise(current, ignoreRepeated: true)

    public init(hidden: Set<MessageMenuAction> = [], order: [MessageMenuAction] = [], showsMediaInfo: Bool = false, showsMessageJSON: Bool = false,
                showsSaveToSavedMessages: Bool = true, showsSelectFromAuthor: Bool = true, showsRepeatMessage: Bool = false) {
        self.hidden = hidden
        self.order = order
        self.showsMediaInfo = showsMediaInfo
        self.showsMessageJSON = showsMessageJSON
        self.showsSaveToSavedMessages = showsSaveToSavedMessages
        self.showsSelectFromAuthor = showsSelectFromAuthor
        self.showsRepeatMessage = showsRepeatMessage
    }

    public static var current: Self {
        let saved = UserDefaults.settings.dictionary(forKey: key)
        func actions(_ key: String) -> [MessageMenuAction] {
            (saved?[key] as? [String] ?? []).compactMap(MessageMenuAction.init(rawValue:))
        }
        return Self(hidden: Set(actions("hidden")), order: actions("order"),
                    showsMediaInfo: saved?["mediaInfo"] as? Bool ?? false, showsMessageJSON: saved?["messageJson"] as? Bool ?? false,
                    showsSaveToSavedMessages: saved?["saveToSavedMessages"] as? Bool ?? true,
                    showsSelectFromAuthor: saved?["selectFromAuthor"] as? Bool ?? true,
                    showsRepeatMessage: saved?["repeatMessage"] as? Bool ?? false)
    }

    public static var changed: Signal<Self, NoError> { value.get() }

    public var orderedItems: [MessageMenuAction] {
        var seen = Set<MessageMenuAction>()
        return (order.filter(\.isMovable) + MessageMenuAction.allCases).filter { seen.insert($0).inserted }
    }

    public func isShown(_ action: MessageMenuAction) -> Bool {
        switch action {
        case .mediaInfo: return showsMediaInfo
        case .messageJson: return showsMessageJSON
        case .saveToSavedMessages: return showsSaveToSavedMessages
        case .selectFromAuthor: return showsSelectFromAuthor
        case .repeatMessage: return showsRepeatMessage
        default: return !hidden.contains(action)
        }
    }

    public mutating func setShown(_ shown: Bool, for action: MessageMenuAction) {
        switch action {
        case .mediaInfo: showsMediaInfo = shown
        case .messageJson: showsMessageJSON = shown
        case .saveToSavedMessages: showsSaveToSavedMessages = shown
        case .selectFromAuthor: showsSelectFromAuthor = shown
        case .repeatMessage: showsRepeatMessage = shown
        default:
            if shown { hidden.remove(action) } else { hidden.insert(action) }
        }
    }

    public mutating func move(_ action: MessageMenuAction, by offset: Int) {
        guard action.isMovable, offset == -1 || offset == 1 else { return }
        var movable = orderedItems.filter(\.isMovable)
        guard let index = movable.firstIndex(of: action), movable.indices.contains(index + offset) else { return }
        movable.swapAt(index, index + offset)
        order = movable == MessageMenuAction.allCases.filter(\.isMovable) ? [] : movable
    }

    public mutating func resetAppearance() {
        hidden = []
        order = []
    }

    public func arranging<Row>(_ rows: [Row], action: (Row) -> MessageMenuAction?) -> [Row] {
        guard !hidden.isEmpty || !order.isEmpty else { return rows }
        let visible = hidden.isEmpty ? rows : rows.filter { row in action(row).map(isShown) ?? true }
        guard !order.isEmpty else { return visible }
        let ranks = Dictionary(uniqueKeysWithValues: orderedItems.enumerated().map { ($0.element, $0.offset) })
        let slots = visible.indices.compactMap { index -> (index: Int, rank: Int)? in
            guard let id = action(visible[index]), id.isMovable, let rank = ranks[id] else { return nil }
            return (index, rank)
        }
        let ordered = slots.sorted { lhs, rhs in
            lhs.rank == rhs.rank ? lhs.index < rhs.index : lhs.rank < rhs.rank
        }
        var result = visible
        for (target, source) in zip(slots, ordered) {
            result[target.index] = visible[source.index]
        }
        return result
    }

    public func save() {
        UserDefaults.settings.set([
            "hidden": hidden.map(\.rawValue).sorted(),
            "order": order.map(\.rawValue),
            "mediaInfo": showsMediaInfo,
            "messageJson": showsMessageJSON,
            "saveToSavedMessages": showsSaveToSavedMessages,
            "selectFromAuthor": showsSelectFromAuthor,
            "repeatMessage": showsRepeatMessage
        ], forKey: Self.key)
        Self.value.set(self)
    }
}
