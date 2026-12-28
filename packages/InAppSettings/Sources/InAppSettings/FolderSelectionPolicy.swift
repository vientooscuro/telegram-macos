import Foundation
import PlatformServices

public enum FolderSelectionPolicy {
    public static func visible<T>(_ items: [T], hideAll: Bool, isAll: (T) -> Bool, isUserFolder: (T) -> Bool) -> [T] {
        guard hideAll, items.contains(where: isUserFolder) else { return items }
        return items.filter { !isAll($0) }
    }

    public static func selected<T: Equatable>(visible: [T], current: T, previous: [T], remembered: T?, first: Bool) -> T? {
        guard let fallback = visible.first else { return nil }
        if first, let remembered, visible.contains(remembered) { return remembered }
        if !first, visible.contains(current) { return current }
        if !first, let index = previous.firstIndex(of: current), index > 0 {
            for candidate in previous[..<index].reversed() where visible.contains(candidate) { return candidate }
        }
        return fallback
    }

    public static func reordered<T: Equatable>(_ items: [T], visible: [T], from: Int, to: Int) -> [T] {
        guard from != to, visible.indices.contains(from), visible.indices.contains(to) else { return items }
        let indices = visible.compactMap { item in items.firstIndex(of: item) }
        guard indices.count == visible.count, Set(indices).count == indices.count else { return items }
        var reordered = visible
        reordered.insert(reordered.remove(at: from), at: to)
        var result = items
        for (index, item) in zip(indices, reordered) { result[index] = item }
        return result
    }
}

public enum LastChatListFolder {
    public static func read(accountId: Int64, defaults: UserDefaults = .settings) -> Int32 {
        Int32(clamping: defaults.integer(forKey: "ForkExtras.lastChatListFilterId.\(accountId)"))
    }

    public static func write(_ id: Int32, accountId: Int64, defaults: UserDefaults = .settings) {
        defaults.set(Int(id), forKey: "ForkExtras.lastChatListFilterId.\(accountId)")
    }
}
