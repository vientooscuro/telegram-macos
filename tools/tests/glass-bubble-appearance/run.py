from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3]
with tempfile.TemporaryDirectory() as directory:
    temp = Path(directory)
    source = (root / "packages/ChatUI/Sources/ChatUI/ChatGlassBubbleAppearance.swift").read_text().replace("import InAppSettings\n", "")
    (temp / "Appearance.swift").write_text(source)
    output = str(temp / "test")
    subprocess.run(["swiftc", str(root / "packages/InAppSettings/Sources/InAppSettings/GlassBubbleStyle.swift"),
                    str(root / "packages/ChatUI/Sources/ChatUI/ChatGlassBubbleRim.swift"), str(temp / "Appearance.swift"),
                    str(Path(__file__).parent / "main.swift"), "-o", output], check=True)
    subprocess.run([output], check=True)
