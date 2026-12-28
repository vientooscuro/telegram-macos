from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3]
sources = root / "submodules/telegram-ios/submodules/SSignalKit/SwiftSignalKit2/Source"
ui = root / "packages/EntertainmentUI/Sources/EntertainmentUI"
with tempfile.TemporaryDirectory() as directory:
    directory = Path(directory)
    subprocess.run(["swiftc", "-emit-module", "-target", "arm64-apple-macosx10.13", "-module-name", "SwiftSignalKit", "-emit-module-path", str(directory / "SwiftSignalKit.swiftmodule"), *map(str, sorted(sources.glob("*.swift")))], check=True)
    worker = (ui / "PanelStickerIndexWorker.swift").read_text()
    for module in ("Postbox", "TelegramCore", "StickerSemanticIndex", "DocumentXPC", "PlatformServices"):
        worker = worker.replace(f"import {module}\n", "")
    source = directory / "Worker.swift"
    source.write_text(worker)
    subprocess.run(["swiftc", "-typecheck", "-target", "arm64-apple-macosx10.13", "-I", str(directory), str(source), str(ui / "PanelStickerIndexWorkQueue.swift"), str(ui / "PanelStickerProcessingGate.swift"), str(ui / "PanelStickerWorkerWritePermit.swift"), str(ui / "PanelStickerLanguagePolicy.swift"), str(root / "tools/tests/sticker-index-worker/stubs.swift")], check=True)
