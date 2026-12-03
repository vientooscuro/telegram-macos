from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3]
scratch = (root / "packages/EntertainmentUI/Sources/EntertainmentUI/PanelStickerReembeddingScratch.swift").read_text().replace("import DocumentXPC\n", "")
stubs = """
enum DocumentStickerPageLimits { static let maximumBytes = 12 * 1024 * 1024 }
enum PanelStickerIndexBuilderError: Error { case indexTooLarge, invalidIndex, unreadableCache, busy }
"""
with tempfile.TemporaryDirectory() as temporary:
    directory = Path(temporary)
    (directory / "Scratch.swift").write_text(stubs + scratch)
    (directory / "main.swift").write_text((root / "tools/tests/sticker-reembedding-scratch/main.swift").read_text())
    executable = directory / "test"
    subprocess.run(["swiftc", str(directory / "Scratch.swift"), str(directory / "main.swift"), "-o", str(executable)], check=True)
    subprocess.run([str(executable), str(directory / "root")], check=True)
