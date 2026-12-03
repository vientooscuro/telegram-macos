from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3]
with tempfile.TemporaryDirectory() as directory:
    output = str(Path(directory) / "test")
    subprocess.run([
        "swiftc",
        str(root / "packages/InAppSettings/Sources/InAppSettings/GlassBubbleStyle.swift"),
        str(Path(__file__).parent / "main.swift"),
        "-o", output,
    ], check=True)
    subprocess.run([output], check=True)
