from pathlib import Path
import os
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3]
signals = root / "submodules/telegram-ios/submodules/SSignalKit/SwiftSignalKit2/Source"
ui = root / "packages/EntertainmentUI/Sources/EntertainmentUI"
with tempfile.TemporaryDirectory() as temporary:
    directory = Path(temporary)
    subprocess.run(["swiftc", "-emit-library", "-emit-module", "-module-name", "SwiftSignalKit", "-emit-module-path", str(directory / "SwiftSignalKit.swiftmodule"), "-o", str(directory / "libSwiftSignalKit.dylib"), *map(str, sorted(signals.glob("*.swift")))], check=True)
    worker = (ui / "PanelStickerIndexWorker.swift").read_text()
    for module in ("Postbox", "TelegramCore", "StickerSemanticIndex", "DocumentXPC", "PlatformServices"):
        worker = worker.replace(f"import {module}\n", "")
    source = directory / "Worker.swift"
    source.write_text(worker)
    executable = directory / "test"
    subprocess.run(["swiftc", "-I", str(directory), "-L", str(directory), "-lSwiftSignalKit", str(source), str(ui / "PanelStickerIndexWorkQueue.swift"), str(ui / "PanelStickerProcessingGate.swift"), str(ui / "PanelStickerWorkerWritePermit.swift"), str(ui / "PanelStickerLanguagePolicy.swift"), str(root / "tools/tests/sticker-index-worker/stubs.swift"), str(root / "tools/tests/sticker-index-worker/main.swift"), "-o", str(executable)], check=True)
    subprocess.run([str(executable)], env={**os.environ, "DYLD_LIBRARY_PATH": str(directory)}, check=True)
    watchdog_source = directory / "WatchdogWorker.swift"
    watchdog_marker = "self.queue.after(300) { [weak self] in\n                    guard let self, self.activityGeneration"
    assert worker.count(watchdog_marker) == 1
    watchdog_source.write_text(worker.replace(watchdog_marker, watchdog_marker.replace("after(300)", "after(0.5)"), 1))
    watchdog_main = directory / "main.swift"
    watchdog_main.write_text((root / "tools/tests/sticker-index-worker/watchdog.swift").read_text())
    watchdog_executable = directory / "watchdog-test"
    subprocess.run(["swiftc", "-I", str(directory), "-L", str(directory), "-lSwiftSignalKit", str(watchdog_source), str(ui / "PanelStickerIndexWorkQueue.swift"), str(ui / "PanelStickerProcessingGate.swift"), str(ui / "PanelStickerWorkerWritePermit.swift"), str(ui / "PanelStickerLanguagePolicy.swift"), str(root / "tools/tests/sticker-index-worker/stubs.swift"), str(watchdog_main), "-o", str(watchdog_executable)], check=True)
    subprocess.run([str(watchdog_executable)], env={**os.environ, "DYLD_LIBRARY_PATH": str(directory)}, check=True)
