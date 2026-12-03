from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3]
source = (root / "packages/ChatUI/Sources/ChatUI/ChatLoomTextBubble.swift").read_text()
method = source.split("    private static let hostedShape =", 1)[1].split("\n}\n\nfinal class ChatLoomHostedBackdrop", 1)[0]
swift = '''
import Foundation
import CoreGraphics
typealias NSColor = String
enum Value: Equatable {
    case string(String), int(Int), bool(Bool), number(Double), record(LoomRecord)
}
struct LoomRecord: Equatable {
    var fields: [String: Value]
    init(shape: [String], values: [Value]) { fields = Dictionary(uniqueKeysWithValues: zip(shape, values)) }
    subscript(_ key: String) -> Value? {
        get { fields[key] }
        set { fields[key] = newValue }
    }
}
enum LoomShape { static func of(sorted: [String]) -> [String] { sorted } }
enum ChatLoomDrawnRecord { static func number(_ n: CGFloat) -> Value { .number(n) } }
enum ChatInputAccessoryLoomContent { static func color(_ c: NSColor) -> String { c } }
final class ChatLoomBubbleImages {
    var admitResult: [String]? = ["fill", "mask"]
    func admit(_ images: [Int]) -> [String]? { admitResult }
}
struct Backdrop {
    let fill = 1, mask = 2
    let frame = CGRect(x: 2, y: 3, width: 40, height: 20)
    let slice = "slice 1 1 1 1"
    let assetScale: CGFloat = 1
    var glass: Value?
    func nativeGlassValue(images: ChatLoomBubbleImages) -> Value? { glass }
    private static let hostedShape =''' + method + '''
}
let images = ChatLoomBubbleImages()
let source = Value.string("source")
if case let .record(value)? = Backdrop(glass: source).hostedValue(revision: 4, baseColor: "base", images: images) {
    precondition(value["glass"] == nil && value["hosted"] == .bool(true) && value["fill"] == .string("fill"))
} else { preconditionFailure() }
if case let .record(value)? = Backdrop(glass: nil).hostedValue(revision: 4, baseColor: "base", images: images) {
    precondition(value["glass"] == nil && value["fill"] == .string("fill"))
} else { preconditionFailure() }
images.admitResult = nil
precondition(Backdrop(glass: source).hostedValue(revision: 4, baseColor: "base", images: images) == nil)
print("Hosted bubble record passed")
'''
with tempfile.TemporaryDirectory() as directory:
    file = Path(directory) / "main.swift"
    binary = Path(directory) / "test"
    file.write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(file), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
