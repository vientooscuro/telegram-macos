from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[3]
doc = root / "packages/DocumentXPC/Sources"
ui = root / "packages/EntertainmentUI/Sources/EntertainmentUI"
model = (doc / "DocumentXPC/DocumentStickerIndex.swift").read_text().split("public extension DocumentClient", 1)[0]
manifest = (doc / "DocumentXPC/DocumentStickerPageManifest.swift").read_text().split("public extension DocumentClient", 1)[0]
parser = (doc / "DocumentServer/DocumentStickerIndexParser.swift").read_text().replace("import DocumentXPC\n", "")
stream_path = doc / "DocumentServer/DocumentStickerImportStream.swift"
stream = stream_path.read_text().replace("import DocumentXPC\n", "") if stream_path.exists() else ""
file_parser = (doc / "DocumentServer/DocumentStickerImportFileParser.swift").read_text().replace("import DocumentXPC\n", "")
output = (doc / "DocumentXPC/DocumentStickerImportOutput.swift").read_text()
builder = (ui / "PanelStickerIndexBuilder.swift").read_text().replace("import DocumentXPC\n", "").replace("import StickerSemanticIndex\n", "")
stubs = """
import Foundation
enum DocumentLimits { static let maximumInputBytes = 64 * 1024 * 1024; static let maximumReplyBytes = 96 * 1024 * 1024 }
enum DocumentWire {
    static func encode<T: Encodable>(_ value: T) -> Data? { try? JSONEncoder().encode(value) }
    static func decode<T: Decodable>(_ type: T.Type, data: Data) -> T? { try? JSONDecoder().decode(type, from: data) }
}
"""
sources = root / "submodules/telegram-ios/submodules/StickerSemanticIndex/Sources"
with tempfile.TemporaryDirectory() as temporary:
    directory = Path(temporary)
    (directory / "Model.swift").write_text(stubs + model + manifest + parser + builder + stream + file_parser + output)
    (directory / "main.swift").write_text((root / "tools/tests/sticker-import-stream/main.swift").read_text())
    executable = directory / "test"
    additional = [sources / name for name in ["StickerIndexRecord.swift", "StickerRanker.swift", "StickerScript.swift"]]
    subprocess.run(["swiftc", "-O", "-DSWIFT_PACKAGE", str(directory / "Model.swift"), str(directory / "main.swift"), *map(str, additional), "-o", str(executable)], check=True)
    if "--capacity-memory" in sys.argv:
        subprocess.run([str(executable), str(directory), "capacity-memory"], check=True)
    else:
        subprocess.run([str(executable), str(directory)], check=True)
        subprocess.run([str(executable), str(directory), "memory"], check=True)
        subprocess.run([str(executable), str(directory), "max-memory"], check=True)
