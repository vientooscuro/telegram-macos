import AppKit
import XCTest
@testable import CaptureExclusion

final class CaptureExclusionManagerTests: XCTestCase {
    func testWindowExclusionSurvivesOtherManagerCleanup() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: .borderless, backing: .buffered, defer: false)
        let first = CaptureExclusionManager()
        let second = CaptureExclusionManager()
        var updates: [(CGRect, Bool)] = []
        CaptureExclusionManager.applyExclusion = { _, rect, enabled in
            updates.append((rect, enabled))
            return true
        }
        defer { CaptureExclusionManager.resetApplyExclusion() }
        let token = first.addRequiredWindowExclusion(for: window)
        XCTAssertNotNil(token)
        _ = second.addExclusion(for: window)
        second.cleanup()
        XCTAssertEqual(updates.last?.1, true)
        XCTAssertGreaterThanOrEqual(updates.last?.0.width ?? 0, 32767)
        first.removeExclusion(token!, for: window)
        XCTAssertEqual(updates.last?.1, false)
    }

    func testRequiredWindowExclusionReportsFailure() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: .borderless, backing: .buffered, defer: false)
        let manager = CaptureExclusionManager()
        CaptureExclusionManager.applyExclusion = { _, _, enabled in !enabled }
        defer { CaptureExclusionManager.resetApplyExclusion() }
        XCTAssertNil(manager.addRequiredWindowExclusion(for: window))
    }
}
