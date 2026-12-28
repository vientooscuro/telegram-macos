from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[3]
mac = root / "packages/PlatformMac/Sources/PlatformMac/Glass"
chat = root / "packages/ChatUI/Sources/ChatUI"
test = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).with_name("main.swift")
sources = [
    root / "packages/PlatformServices/Sources/PlatformServices/PlatformMaskedGlass.swift",
    mac / "MacMaskedGlass.swift",
    chat / "ChatGlassBubbleAppearance.swift",
]
if test.parent.name == "glass-bubble-native":
    sources.append(chat / "ChatGlassBubbleNativeView.swift")
with tempfile.TemporaryDirectory() as directory:
    view = Path(directory) / "NativeView.swift"
    text = [Path(__file__).with_name("Platform.swift").read_text()]
    container = (mac / "MacGlassContainer.swift").read_text()
    text.append(container[container.index("public class GlassContentView"):container.index("@available(macOS 26.0")])
    for source in sources:
        text.extend(line for line in source.read_text().splitlines() if not line.startswith("import "))
    view.write_text("\n".join(text))
    binary = Path(directory) / "test"
    subprocess.run(["xcrun", "swiftc", str(view), str(mac / "MacGlassRim.swift"),
                    str(root / "packages/InAppSettings/Sources/InAppSettings/GlassBubbleStyle.swift"),
                    str(test), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
