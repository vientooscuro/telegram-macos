#!/usr/bin/env python3
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3]
source = root / "packages/InAppSettings/Sources/InAppSettings"
tests = root / "tools/tests/enhanced-power-saving"

with tempfile.TemporaryDirectory() as directory:
    temporary = Path(directory)
    settings = (source / "BaseApplicationSettings.swift").read_text()
    lite = temporary / "LiteMode.swift"
    lite.write_text("import Foundation\n" + settings[settings.index("public enum LiteModeKey"):settings.index("public struct BaseApplicationSettings")])
    for inputs, name in [
        ([source / "ForkPowerSavingState.swift", tests / "main.swift"], "account"),
        ([lite, tests / "lite/main.swift"], "lite"),
        ([lite, source / "ForkPowerSavingState.swift", tests / "joint/main.swift"], "joint"),
    ]:
        binary = temporary / name
        subprocess.run(["swiftc", *map(str, inputs), "-o", str(binary)], check=True)
        subprocess.run([str(binary)], check=True)
