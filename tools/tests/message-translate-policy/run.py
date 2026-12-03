from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3]
with tempfile.TemporaryDirectory() as directory:
    executable = str(Path(directory) / "test")
    subprocess.run(["swiftc", str(root / "packages/ChatUI/Sources/ChatUI/MessageTranslatePolicy.swift"), str(root / "tools/tests/message-translate-policy/main.swift"), "-o", executable], check=True)
    subprocess.run([executable], check=True)
