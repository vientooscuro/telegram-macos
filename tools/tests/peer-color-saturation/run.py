from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3]
source = root / "packages/ColorPalette/Sources/ColorPalette/PeerColorSaturationAdjustment.swift"
stub = """import AppKit
public enum PeerNameColors {
    public struct Colors {
        public let main: NSColor
        public let secondary: NSColor?
        public let tertiary: NSColor?
        public init(main: NSColor, secondary: NSColor?, tertiary: NSColor?) {
            self.main = main
            self.secondary = secondary
            self.tertiary = tertiary
        }
    }
}
"""
with tempfile.TemporaryDirectory() as directory:
    stub_path = Path(directory) / "Stub.swift"
    stub_path.write_text(stub)
    output = str(Path(directory) / "test")
    subprocess.run(["swiftc", str(stub_path), str(source), str(Path(__file__).parent / "main.swift"), "-o", output], check=True)
    subprocess.run([output], check=True)
