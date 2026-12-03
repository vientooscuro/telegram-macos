from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3]
model = (root / "packages/DocumentXPC/Sources/DocumentXPC/DocumentStickerIndex.swift").read_text()
model = model.split("public extension DocumentClient", 1)[0]
parser = (root / "packages/DocumentXPC/Sources/DocumentServer/DocumentStickerIndexParser.swift").read_text()
parser = parser.replace("import DocumentXPC\n", "")
stubs = """
import Foundation
enum DocumentLimits { static let maximumInputBytes = 64 * 1024 * 1024 }
enum DocumentWire {
    static func encode<T: Encodable>(_ value: T) -> Data? { try? JSONEncoder().encode(value) }
    static func decode<T: Decodable>(_ type: T.Type, data: Data) -> T? { try? JSONDecoder().decode(type, from: data) }
}
"""
with tempfile.TemporaryDirectory() as directory:
    directory = Path(directory)
    (directory / "Model.swift").write_text(stubs + model + parser)
    (directory / "main.swift").write_text((root / "tools/tests/sticker-index-metadata/main.swift").read_text())
    subprocess.run(["swiftc", str(directory / "Model.swift"), str(directory / "main.swift"), "-o", str(directory / "test")], check=True)
    subprocess.run([str(directory / "test")], check=True)
