from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3]
ui = root / "packages/EntertainmentUI/Sources/EntertainmentUI"
model = (root / "packages/DocumentXPC/Sources/DocumentXPC/DocumentStickerIndex.swift").read_text().split("public extension DocumentClient", 1)[0]
sources = root / "submodules/telegram-ios/submodules/StickerSemanticIndex/Sources"
stubs = "import Foundation\nenum DocumentLimits { static let maximumInputBytes = 64 * 1024 * 1024 }\n"
with tempfile.TemporaryDirectory() as temporary:
    directory = Path(temporary)
    (directory / "Model.swift").write_text(stubs + model)
    selection = (ui / "PanelStickerSearchTerms.swift").read_text().replace("import DocumentXPC\n", "").replace("import StickerSemanticIndex\n", "")
    (directory / "Selection.swift").write_text(selection)
    executable = directory / "test"
    subprocess.run(["swiftc", "-DSWIFT_PACKAGE", str(directory / "Model.swift"), str(directory / "Selection.swift"), str(ui / "PanelStickerLanguagePolicy.swift"), str(sources / "StickerScript.swift"), str(sources / "StickerRanker.swift"), str(root / "tools/tests/sticker-language-search/main.swift"), "-o", str(executable)], check=True)
    subprocess.run([str(executable)], check=True)
