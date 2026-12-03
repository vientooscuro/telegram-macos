from pathlib import Path
import subprocess
import tempfile
root = Path(__file__).resolve().parents[3]
source = (root / 'packages/ChatUI/Sources/ChatUI/ChatLoomAppearancePreview.swift').read_text()
start = source.index('private func previewGlassAvailability(')
end = source.index('\npublic final class ChatLoomAppearancePreview', start)
function = source[start:end]
fixture = '''
import Foundation
struct LoomRecord: Equatable {
    var fields: [String: Value]
    init(_ fields: [String: Value]) { self.fields = fields }
    var keys: [String] { Array(fields.keys) }
    subscript(_ key: String) -> Value? { get { fields[key] } set { fields[key] = newValue } }
}
indirect enum Value: Equatable { case string(String), bool(Bool), list([Value]), record(LoomRecord), null }
''' + function + '''
let glass = Value.record(LoomRecord(["source": .string("chat-glass:one"), "available": .bool(false)]))
let row = Value.record(LoomRecord(["bubble": .record(LoomRecord(["glass": glass])), "other": .string("keep")]))
let output = previewGlassAvailability(row) { $0 == "chat-glass:one" }
guard case let .record(fields) = output, case let .record(bubble)? = fields["bubble"], case let .record(updated)? = bubble["glass"] else { fatalError() }
precondition(updated["available"] == .bool(true) && fields["other"] == .string("keep"))
precondition(previewGlassAvailability(output) { _ in true } == output)
precondition(previewGlassAvailability(row) { _ in false } == row)
let nested = Value.list([row, .record(LoomRecord(["source": .string("not-glass"), "available": .bool(false)]))])
let next = previewGlassAvailability(nested) { _ in true }
guard case let .list(entries) = next, case let .record(other) = entries[1] else { fatalError() }
precondition(other["available"] == .bool(false))
print("Preview glass availability passed")
'''
with tempfile.TemporaryDirectory() as directory:
    path = Path(directory) / 'main.swift'
    binary = Path(directory) / 'test'
    path.write_text(fixture)
    subprocess.run(['xcrun', 'swiftc', str(path), '-o', str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
