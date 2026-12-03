from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3]
client = root / "packages/DocumentXPC/Sources/DocumentXPC/DocumentStickerJSONL.swift"
server = root / "packages/DocumentXPC/Sources/DocumentServer/DocumentStickerJSONLParser.swift"
with tempfile.TemporaryDirectory() as temporary:
    directory = Path(temporary)
    (directory / "Client.swift").write_text(client.read_text().split("public extension DocumentClient", 1)[0])
    (directory / "Parser.swift").write_text(server.read_text().replace("import DocumentXPC\n", ""))
    selection = root / "packages/EntertainmentUI/Sources/EntertainmentUI/PanelStickerJSONLSelection.swift"
    (directory / "Selection.swift").write_text(selection.read_text().replace("import DocumentXPC\n", ""))
    progress = root / "packages/EntertainmentUI/Sources/EntertainmentUI/PanelStickerJSONLProgress.swift"
    (directory / "Progress.swift").write_text("enum PanelStickerIndexBuilderError: Error { case publicationUncertain, persistenceFailed }\n" + progress.read_text())
    inbox = root / "packages/EntertainmentUI/Sources/EntertainmentUI/PanelStickerJSONLInbox.swift"
    (directory / "Inbox.swift").write_text(inbox.read_text().replace("import DocumentXPC\n", ""))
    embeddings = root / "packages/EntertainmentUI/Sources/EntertainmentUI/PanelStickerJSONLEmbeddings.swift"
    (directory / "Embeddings.swift").write_text(embeddings.read_text().replace("import StickerSemanticIndex\n", ""))
    script = root / "submodules/telegram-ios/submodules/StickerSemanticIndex/Sources/StickerScript.swift"
    permit = root / "packages/EntertainmentUI/Sources/EntertainmentUI/PanelStickerWorkerWritePermit.swift"
    executable = directory / "test"
    subprocess.run(["swiftc", str(directory / "Client.swift"), str(directory / "Parser.swift"), str(directory / "Selection.swift"), str(directory / "Progress.swift"), str(directory / "Inbox.swift"), str(directory / "Embeddings.swift"), str(script), str(permit), str(root / "tools/tests/sticker-jsonl-import/main.swift"), "-o", str(executable)], check=True)
    subprocess.run([str(executable)], check=True)
