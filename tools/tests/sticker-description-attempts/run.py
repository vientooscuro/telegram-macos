from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3]
source = root / "packages/EntertainmentUI/Sources/EntertainmentUI/PanelStickerDescriptionAttempts.swift"
test = root / "tools/tests/sticker-description-attempts/main.swift"
with tempfile.TemporaryDirectory() as directory:
    executable = Path(directory) / "test"
    subprocess.run(["swiftc", "-parse-as-library", str(source), str(test), "-o", str(executable)], check=True)
    subprocess.run([str(executable)], check=True)
