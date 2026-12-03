from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3]
source = root / "packages/ChatUI/Sources/ChatUI/ChatGlassBubbleNativeView.swift"
test = Path(__file__).with_name("main.swift")
with tempfile.TemporaryDirectory() as directory:
    view = Path(directory) / "NativeView.swift"
    text = source.read_text()
    gradient = (root / "packages/ChatUI/Sources/ChatUI/ChatGradientModel.swift").read_text()
    slice_layer = gradient.split("final class ChatBubbleSliceLayer:", 1)[1].split("\npublic final class ChatMessageBubbleBackdrop", 1)[0]
    slice_layer = "final class ChatBubbleSliceLayer:" + slice_layer.replace("SimpleLayer", "CALayer").replace("System.backingScale", "1").replace("image.0.backingSize", "NSSize(width: image.0.width, height: image.0.height)")
    view.write_text(text.replace("import LoomCore\n", "").replace("import LoomUI\n", "") + "\n" + slice_layer)
    binary = Path(directory) / "test"
    subprocess.run(["xcrun", "swiftc", str(view), str(test), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
