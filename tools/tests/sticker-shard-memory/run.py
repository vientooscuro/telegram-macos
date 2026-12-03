from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3]
doc = root / "packages/DocumentXPC/Sources"
ui = root / "packages/EntertainmentUI/Sources/EntertainmentUI"
model = (doc / "DocumentXPC/DocumentStickerIndex.swift").read_text().split("public extension DocumentClient", 1)[0]
shards = (doc / "DocumentXPC/DocumentStickerShardIndex.swift").read_text().split("public extension DocumentClient", 1)[0]
parser = (doc / "DocumentServer/DocumentStickerIndexParser.swift").read_text().replace("import DocumentXPC\n", "")
shard_parser = (doc / "DocumentServer/DocumentStickerShardParser.swift").read_text().replace("import DocumentXPC\n", "")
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
    (directory / "Model.swift").write_text(stubs + model + shards + parser + shard_parser + builder)
    (directory / "main.swift").write_text((root / "tools/tests/sticker-shard-memory/main.swift").read_text())
    executable = directory / "test"
    additional = [sources / name for name in ["StickerIndexRecord.swift", "StickerRanker.swift", "StickerScript.swift"]]
    subprocess.run(["swiftc", "-O", "-DSWIFT_PACKAGE", str(directory / "Model.swift"), str(directory / "main.swift"), str(ui / "PanelStickerAtomicShards.swift"), *map(str, additional), "-o", str(executable)], check=True)
    data = directory / "data"
    data.mkdir(mode=0o700)
    subprocess.run([str(executable), "prepare", str(data)], check=True)
    subprocess.run([str(executable), "read", str(data)], check=True)
