from pathlib import Path
import subprocess

root = Path(__file__).resolve().parents[3]
subprocess.run(["swift", "test", "--package-path", str(root / "packages/ColorPalette"), "--filter", "PeerColorSaturationTests"], check=True)
