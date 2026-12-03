from pathlib import Path
import os
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3]
sources = root / "submodules/telegram-ios/submodules/SSignalKit/SwiftSignalKit2/Source"
ui = root / "packages/EntertainmentUI/Sources/EntertainmentUI"
with tempfile.TemporaryDirectory() as directory:
    directory = Path(directory)
    subprocess.run(["swiftc", "-emit-library", "-emit-module", "-module-name", "SwiftSignalKit", "-emit-module-path", str(directory / "SwiftSignalKit.swiftmodule"), "-o", str(directory / "libSwiftSignalKit.dylib"), *map(str, sorted(sources.glob("*.swift")))], check=True)
    subprocess.run(["swiftc", "-I", str(directory), "-L", str(directory), "-lSwiftSignalKit", str(ui / "PanelStickerAccountOwnerRegistry.swift"), str(ui / "PanelStickerOwnerAvailability.swift"), str(root / "tools/tests/sticker-owner-availability/main.swift"), "-o", str(directory / "test")], check=True)
    subprocess.run([str(directory / "test")], env={**os.environ, "DYLD_LIBRARY_PATH": str(directory)}, check=True)
