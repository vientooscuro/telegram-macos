import XCTest
@testable import LoomCompiler
@testable import LoomCore
import LoomTelegram

final class GeneralSettingsFlowTests: XCTestCase {
    private func source() throws -> String {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        return try String(contentsOf: root.appendingPathComponent("SettingsUI/Sources/SettingsUI/Loom/settings.general.loom"), encoding: .utf8)
    }

    private func elements(_ runtime: LoomRuntime, _ match: (Element) -> Bool) -> [Element] {
        _ = runtime.flush()
        var out: [Element] = []
        func visit(_ e: Element) { if match(e) { out.append(e) }; e.children.forEach(visit) }
        visit(runtime.root)
        return out
    }

    private func ids(_ runtime: LoomRuntime) -> [String] {
        elements(runtime, { !$0.style.id.isEmpty }).map { $0.style.id }
    }

    private func tap(_ runtime: LoomRuntime, _ id: String) throws {
        let row = try XCTUnwrap(elements(runtime, { $0.style.id == id }).first, id)
        runtime.perform(action: try XCTUnwrap(row.style.onTap), on: row)
    }

    private static func state(predict: Bool = true, assistant: Bool = false, forceTouch: Int = 1, sending: String = "enter") -> Value {
        var fields: [String: Value] = ["ready": .bool(true), "predictEmoji": .bool(predict), "showAssistant": .bool(assistant), "forceTouch": .int(forceTouch), "sending": .string(sending), "liteMode": .bool(true), "plugins": .bool(true)]
        for key in ["spellWhileTyping", "spellGrammar", "spellAuto", "emojiReplacements", "bigEmoji", "contactsTab", "callsTab", "statusBar", "previewChats", "rtf", "largePhotos", "profileId"] {
            fields[key] = .bool(false)
        }
        return .record(fields)
    }

    private final class Harness {
        var calls: [String] = []
        var push: ((Value) -> Void)?
        var cameraPush: ((Value) -> Void)?
        let libraries = LoomTelegramLibraries.registry()

        init() {
            libraries.implementSource("generalSettings.roundVideoCamera") { [unowned self] _, _, update in
                self.cameraPush = update
                return { self.cameraPush = nil }
            }
            libraries.implementSource("generalSettings.state") { [unowned self] _, _, update in
                self.push = update
                return { self.push = nil }
            }
            libraries.implementAction("ui.reveal") { [unowned self] args, _ in self.calls.append("reveal " + args[0].text) }
            for name in ["toggle", "setForceTouch", "setSending", "open"] {
                libraries.implementAction("generalSettings." + name) { [unowned self] args, _ in
                    self.calls.append(([name] + args.map { $0.text }).joined(separator: " "))
                }
            }
        }
    }

    private func runtime(_ h: Harness, focus: String = "") throws -> LoomRuntime {
        let doc = try Document(data: LoomCompiler.compile(try source(), prelude: LoomPrelude.telegram, libraries: h.libraries, trust: .app).encoded())
        XCTAssertEqual(doc.meta["commandBackKeyPassThrough"], .bool(true))
        XCTAssertEqual(doc.meta["swipeBackUsesDistanceThreshold"], .bool(true))
        let runtime = LoomRuntime(document: doc, initialState: ["focus": .string(focus)], libraries: h.libraries, trust: .app)
        runtime.activateSources()
        _ = runtime.flush()
        return runtime
    }

    private func pump(_ runtime: LoomRuntime) {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        _ = runtime.flush()
    }

    func testSmartStickerSearchFocusWaitsForSettings() throws {
        let h = Harness()
        let runtime = try runtime(h, focus: "smartStickerSearch")
        _ = runtime.handle("appear")
        XCTAssertFalse(h.calls.contains("reveal smartStickerSearch"))
        h.push?(Self.state())
        pump(runtime)
        XCTAssertTrue(h.calls.contains("reveal smartStickerSearch"))
    }

    func testGeneralSettingsSearchFindsAndRevealsMatchingRow() throws {
        let h = Harness()
        let runtime = try runtime(h)
        h.push?(Self.state())
        runtime.set("generalSearch", .string("smart"))
        pump(runtime)
        XCTAssertTrue(ids(runtime).contains("generalSearchResult.smartStickerSearch"))
        XCTAssertFalse(ids(runtime).contains("generalSearchResult.stopAfterVoice"))
        runtime.set("generalSearch", .string("no-such-setting-xyz"))
        pump(runtime)
        XCTAssertTrue(ids(runtime).contains("generalSettingsSearchEmpty"))
        runtime.set("generalSearch", .string("smart"))
        pump(runtime)
        try tap(runtime, "generalSearchResult.smartStickerSearch")
        pump(runtime)
        XCTAssertEqual(runtime.value(of: "generalSearch"), .string(""))
        XCTAssertTrue(h.calls.contains("reveal smartStickerSearch"))
    }

    func testGeneralSearchCoversNamedSettings() throws {
        let source = try source()
        let regex = try NSRegularExpression(pattern: #"(?:SwitchRow|LinkRow)\(title: l10n\("([^"]+)"\).*?id: "([^"]+)""#)
        let ns = source as NSString
        let matches = regex.matches(in: source, range: NSRange(location: 0, length: ns.length))
        XCTAssertGreaterThan(matches.count, 100)
        for match in matches {
            let key = ns.substring(with: match.range(at: 1))
            let id = ns.substring(with: match.range(at: 2))
            XCTAssertTrue(source.contains("[\"id\": \"\(id)\", \"title\": l10n(\"\(key)\")"), id)
        }
    }

    func testRoundVideoCameraSettingsFollowCapabilities() throws {
        let h = Harness()
        let runtime = try runtime(h)
        h.push?(Self.state())
        h.cameraPush?(.record(["focus": .bool(false), "remember": .bool(false), "rear": .bool(false), "keepZoom": .bool(false), "resetZoom": .bool(false), "canFocus": .bool(false), "canSelect": .bool(false), "canRear": .bool(false), "hasCamera": .bool(false)]))
        XCTAssertFalse(ids(runtime).contains("roundVideoFocusOnTap"))
        XCTAssertFalse(ids(runtime).contains("roundVideoRemembersCamera"))
        h.cameraPush?(.record(["focus": .bool(false), "remember": .bool(false), "rear": .bool(false), "keepZoom": .bool(false), "resetZoom": .bool(false), "canFocus": .bool(true), "canSelect": .bool(true), "canRear": .bool(true), "hasCamera": .bool(true)]))
        XCTAssertTrue(ids(runtime).contains("roundVideoFocusOnTap"))
        XCTAssertTrue(ids(runtime).contains("roundVideoRemembersCamera"))
        XCTAssertTrue(ids(runtime).contains("roundVideoStartsWithRear"))
        try tap(runtime, "roundVideoFocusOnTap")
        pump(runtime)
        XCTAssertTrue(h.calls.contains("toggle roundVideoFocusOnTap"))
    }

    func testCompilesOnlyForApps() throws {
        XCTAssertThrowsError(try LoomCompiler.compile(try source(), prelude: LoomPrelude.telegram, libraries: LoomTelegramLibraries.registry(), trust: .user))
    }

    func testRowsFollowTheSettings() throws {
        let h = Harness()
        let runtime = try runtime(h)
        h.push?(Self.state())
        XCTAssertEqual(ids(runtime), ["liteMode", "spellWhileTyping", "spellGrammar", "spellAuto", "emojiReplacements", "bigEmoji", "contactsTab", "callsTab", "statusBar", "previewChats", "shortcuts", "rtf", "largePhotos", "forceTouchReply", "forceTouchEdit", "forceTouchForward", "forceTouchReact", "sendEnter", "sendCmdEnter", "calls", "profileId", "plugins"])
        h.push?(Self.state(predict: false, assistant: true))
        let all = ids(runtime)
        XCTAssertTrue(all.contains("predictEmoji"))
        XCTAssertFalse(all.contains("contactsTab"))
    }

    func testActions() throws {
        let h = Harness()
        let runtime = try runtime(h)
        h.push?(Self.state())
        for id in ["liteMode", "spellGrammar", "callsTab", "shortcuts", "rtf", "forceTouchReact", "sendCmdEnter", "calls", "profileId", "plugins"] {
            try tap(runtime, id)
        }
        pump(runtime)
        XCTAssertEqual(h.calls, ["open liteMode", "toggle spellGrammar", "toggle callsTab", "open shortcuts", "toggle rtf", "setForceTouch react", "setSending cmdEnter", "open calls", "toggle profileId", "open plugins"])
    }
}
