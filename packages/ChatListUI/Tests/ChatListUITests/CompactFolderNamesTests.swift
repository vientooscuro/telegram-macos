import AppKit
import XCTest
@testable import ChatListUI

final class CompactFolderNamesTests: XCTestCase {
    func testChangingCompactPreferenceReshapesSameFolderTitle() {
        let key = "ForkChatDiagnosticPreference.compactFolderNames"
        let defaults = UserDefaults.standard
        let original = defaults.object(forKey: key)
        defer {
            if let original { defaults.set(original, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
        let text = ChatListFolderStripText()
        defaults.set(false, forKey: key)
        let regular = text.title("Important messages", entities: [], isPremium: true, animatesEmoji: true, color: .labelColor, id: "1")
        defaults.set(true, forKey: key)
        let compact = text.title("Important messages", entities: [], isPremium: true, animatesEmoji: true, color: .labelColor, id: "1")
        XCTAssertGreaterThan(regular.size.width, compact.size.width)
        defaults.set(false, forKey: key)
        let restored = text.title("Important messages", entities: [], isPremium: true, animatesEmoji: true, color: .labelColor, id: "1")
        XCTAssertEqual(restored.size.width, regular.size.width, accuracy: 0.01)
    }
}
