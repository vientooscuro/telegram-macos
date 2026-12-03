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
    coordinator = (ui / "StickerIndexAccountsCoordinator.swift").read_text()
    for module in ("InAppSettings", "TelegramCore"):
        coordinator = coordinator.replace(f"import {module}\n", "")
    source = directory / "Coordinator.swift"
    source.write_text(coordinator)
    executable = directory / "test"
    subprocess.run(["swiftc", "-I", str(directory), "-L", str(directory), "-lSwiftSignalKit", str(source), str(root / "packages/InAppSettings/Sources/InAppSettings/SmartStickerIndexStatus.swift"), str(root / "tools/tests/sticker-accounts-coordinator/stubs.swift"), str(root / "tools/tests/sticker-accounts-coordinator/main.swift"), "-o", str(executable)], check=True)
    subprocess.run([str(executable)], env={**os.environ, "DYLD_LIBRARY_PATH": str(directory)}, check=True)
