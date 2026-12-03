from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3]
with tempfile.TemporaryDirectory() as directory:
    executable = Path(directory) / "test"
    subprocess.run(["swiftc", str(root / "packages/InAppSettings/Sources/InAppSettings/MentionSuffixPolicy.swift"), str(root / "tools/tests/mention-suffix/main.swift"), "-o", str(executable)], check=True)
    subprocess.run([str(executable)], check=True)
