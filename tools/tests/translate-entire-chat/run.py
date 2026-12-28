from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3]
with tempfile.TemporaryDirectory() as directory:
    executable = str(Path(directory) / "test")
    subprocess.run(["swiftc", str(root / "packages/FeatureScreensUI/Sources/FeatureScreensUI/TranslateUI/TranslateEntireChatDispatch.swift"), str(root / "tools/tests/translate-entire-chat/main.swift"), "-o", executable], check=True)
    subprocess.run([executable], check=True)
