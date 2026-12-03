from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[3]
doc = root / "packages/DocumentXPC/Sources"
ui = root / "packages/EntertainmentUI/Sources/EntertainmentUI"
model = (doc / "DocumentXPC/DocumentStickerIndex.swift").read_text().split("public extension DocumentClient", 1)[0]
shards = (doc / "DocumentXPC/DocumentStickerShardIndex.swift").read_text().split("public extension DocumentClient", 1)[0]
manifest = (doc / "DocumentXPC/DocumentStickerPageManifest.swift").read_text().split("public extension DocumentClient", 1)[0]
manifest_parser = (doc / "DocumentServer/DocumentStickerPageManifestParser.swift").read_text().replace("import DocumentXPC\n", "")
parser = (doc / "DocumentServer/DocumentStickerIndexParser.swift").read_text().replace("import DocumentXPC\n", "")
shard_parser = (doc / "DocumentServer/DocumentStickerShardParser.swift").read_text().replace("import DocumentXPC\n", "")
stream = (doc / "DocumentServer/DocumentStickerStreamAccumulator.swift").read_text().replace("import DocumentXPC\n", "")
file_parser = (doc / "DocumentServer/DocumentStickerPageFileParser.swift").read_text().replace("import DocumentXPC\n", "")
builder = (ui / "PanelStickerIndexBuilder.swift").read_text().replace("import DocumentXPC\n", "").replace("import StickerSemanticIndex\n", "")
shard_builder = (ui / "PanelStickerShardBuilder.swift").read_text().replace("import DocumentXPC\n", "").replace("import StickerSemanticIndex\n", "")
page_partition = (ui / "PanelStickerPagePartition.swift").read_text().replace("import DocumentXPC\n", "").replace("import StickerSemanticIndex\n", "")
page_updates = (ui / "PanelStickerPageUpdates.swift").read_text().replace("import DocumentXPC\n", "").replace("import StickerSemanticIndex\n", "")
page_header = (ui / "PanelStickerPageHeader.swift").read_text().replace("import DocumentXPC\n", "")
page_catalog = (ui / "PanelStickerPageCatalog.swift").read_text().replace("import DocumentXPC\n", "").replace("import StickerSemanticIndex\n", "")
rank_merge = (ui / "PanelStickerRankMerge.swift").read_text().replace("import StickerSemanticIndex\n", "")
rank_safety = (ui / "PanelStickerRankSafety.swift").read_text()
write_permit = (ui / "PanelStickerWorkerWritePermit.swift").read_text()
atomic_pages = (ui / "PanelStickerAtomicPages.swift").read_text().replace("import DocumentXPC\n", "")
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
    (directory / "Model.swift").write_text(stubs + model + shards + manifest + manifest_parser + parser + shard_parser + stream + file_parser + builder + shard_builder + page_partition + page_updates + page_header + page_catalog + rank_merge + rank_safety + write_permit + atomic_pages)
    (directory / "main.swift").write_text((root / "tools/tests/sticker-shard-parser/main.swift").read_text())
    executable = directory / "test"
    additional = [sources / name for name in ["StickerIndexRecord.swift", "StickerRanker.swift", "StickerScript.swift"]]
    subprocess.run(["swiftc", "-DSWIFT_PACKAGE", str(directory / "Model.swift"), str(directory / "main.swift"), str(ui / "PanelStickerAtomicShards.swift"), *map(str, additional), "-o", str(executable)], check=True)
    args = [str(executable), "capacity-memory"] if "--capacity-memory" in sys.argv else [str(executable)]
    subprocess.run(args, check=True)
