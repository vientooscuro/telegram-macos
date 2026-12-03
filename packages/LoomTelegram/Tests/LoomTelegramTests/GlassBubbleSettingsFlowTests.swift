import XCTest
@testable import LoomCompiler
@testable import LoomCore
import LoomTelegram

final class GlassBubbleSettingsFlowTests: XCTestCase {
    func testToggleAndEachTintAndRimControl() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        let source = try String(contentsOf: root.appendingPathComponent("SettingsUI/Sources/SettingsUI/Loom/settings.general.loom"), encoding: .utf8)
        let libraries = LoomTelegramLibraries.registry()
        var push: ((Value) -> Void)?
        var pushGeneral: ((Value) -> Void)?
        var calls: [(String, [Value])] = []
        libraries.implementSource("generalSettings.state") { _, _, update in
            pushGeneral = update
            return { pushGeneral = nil }
        }
        libraries.implementSource("generalSettings.glassBubbles") { _, _, update in
            push = update
            return { push = nil }
        }
        libraries.implementAction("generalSettings.toggleGlassBubbles") { args, _ in
            calls.append(("toggle", args))
        }
        libraries.implementAction("generalSettings.setGlassBubbleLevel") { args, _ in
            calls.append(("level", args))
        }
        let document = try Document(data: LoomCompiler.compile(source, prelude: LoomPrelude.telegram, libraries: libraries, trust: .app).encoded())
        let runtime = LoomRuntime(document: document, initialState: [:], libraries: libraries, trust: .app)
        runtime.activateSources()
        func elements(_ match: (Element) -> Bool) -> [Element] {
            _ = runtime.flush()
            var found: [Element] = []
            func visit(_ element: Element) {
                if match(element) { found.append(element) }
                element.children.forEach(visit)
            }
            visit(runtime.root)
            return found
        }
        func state(enabled: Bool) -> Value {
            .record(["enabled": .bool(enabled), "available": .bool(true), "tint": .int(25), "top": .int(95), "sides": .int(20), "bottom": .int(55), "tintIndex": .int(3), "topIndex": .int(10), "sidesIndex": .int(2), "bottomIndex": .int(6)])
        }
        pushGeneral?(.record(["ready": .bool(true)]))
        push?(state(enabled: false))
        XCTAssertTrue(elements { $0.kind == .stepSlider }.isEmpty)
        let toggle = try XCTUnwrap(elements { $0.style.id == "glassBubbles" }.first)
        runtime.perform(action: try XCTUnwrap(toggle.style.onTap), on: toggle)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(calls.map { $0.0 }, ["toggle"])
        push?(state(enabled: true))
        let sliders = elements { $0.kind == .stepSlider }
        XCTAssertEqual(sliders.count, 4)
        for (index, slider) in sliders.enumerated() {
            runtime.perform(action: try XCTUnwrap(slider.style.onChange), on: slider, arguments: [.int(index + 1)])
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(calls.dropFirst().map { $0.0 }, ["level", "level", "level", "level"])
        XCTAssertEqual(calls.dropFirst().map { $0.1 }, [[.string("tint"), .int(1)], [.string("top"), .int(2)], [.string("sides"), .int(3)], [.string("bottom"), .int(4)]])
    }
}
