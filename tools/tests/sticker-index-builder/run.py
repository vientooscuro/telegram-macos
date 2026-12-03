from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3]
model = (root / "packages/DocumentXPC/Sources/DocumentXPC/DocumentStickerIndex.swift").read_text().split("public extension DocumentClient", 1)[0]
parser = (root / "packages/DocumentXPC/Sources/DocumentServer/DocumentStickerIndexParser.swift").read_text().replace("import DocumentXPC\n", "")
builder = (root / "packages/EntertainmentUI/Sources/EntertainmentUI/PanelStickerIndexBuilder.swift").read_text().replace("import DocumentXPC\n", "").replace("import StickerSemanticIndex\n", "")
reembedding = (root / "packages/EntertainmentUI/Sources/EntertainmentUI/PanelStickerIndexReembedding.swift").read_text().replace("import DocumentXPC\n", "").replace("import StickerSemanticIndex\n", "")
header = (root / "packages/EntertainmentUI/Sources/EntertainmentUI/PanelStickerPageHeader.swift").read_text().replace("import DocumentXPC\n", "")
catalog = (root / "packages/EntertainmentUI/Sources/EntertainmentUI/PanelStickerPageCatalog.swift").read_text().replace("import DocumentXPC\n", "").replace("import StickerSemanticIndex\n", "")
partition = (root / "packages/EntertainmentUI/Sources/EntertainmentUI/PanelStickerPagePartition.swift").read_text().replace("import DocumentXPC\n", "").replace("import StickerSemanticIndex\n", "")
plan = (root / "packages/EntertainmentUI/Sources/EntertainmentUI/PanelStickerPageMutationPlan.swift").read_text().replace("import StickerSemanticIndex\n", "")
scratch = (root / "packages/EntertainmentUI/Sources/EntertainmentUI/PanelStickerReembeddingScratch.swift").read_text().replace("import DocumentXPC\n", "")
manifest = (root / "packages/DocumentXPC/Sources/DocumentXPC/DocumentStickerPageManifest.swift").read_text().split("public extension DocumentClient", 1)[0]
sources = root / "submodules/telegram-ios/submodules/StickerSemanticIndex/Sources"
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
    (directory / "Model.swift").write_text(stubs + model + manifest + parser + builder + header + catalog + plan + scratch + reembedding + partition)
    (directory / "main.swift").write_text((root / "tools/tests/sticker-index-builder/main.swift").read_text())
    additional = [sources / name for name in ["StickerIndexRecord.swift", "StickerRanker.swift", "StickerScript.swift"]]
    subprocess.run(["swiftc", "-DSWIFT_PACKAGE", str(directory / "Model.swift"), str(directory / "main.swift"), *map(str, additional), "-o", str(directory / "test")], check=True)
    subprocess.run([str(directory / "test")], check=True)
