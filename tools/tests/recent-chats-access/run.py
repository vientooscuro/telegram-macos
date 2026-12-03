from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3]
sources = root / "packages/TelegramContext/Sources/TelegramContext"
tests = Path(__file__).parent
with tempfile.TemporaryDirectory() as directory:
    directory = Path(directory)
    for name in ("RecentChatsAccessPolicy.swift", "RecentChatsAppActions.swift"):
        contents = (sources / name).read_text().replace("import InAppSettings\n", "").replace("import Postbox\n", "").replace("import SwiftSignalKit\n", "")
        (directory / name).write_text(contents)
    (directory / "main.swift").write_text((tests / "context-main.swift").read_text())
    subprocess.run(["swiftc", str(tests / "context-stub.swift"), str(directory / "RecentChatsAccessPolicy.swift"), str(directory / "RecentChatsAppActions.swift"), str(directory / "main.swift"), "-o", str(directory / "test")], check=True)
    subprocess.run([str(directory / "test")], check=True)
