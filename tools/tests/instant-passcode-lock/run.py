import pathlib
import subprocess
import tempfile

root = pathlib.Path(__file__).resolve().parents[3]
with tempfile.TemporaryDirectory() as directory:
    executable = pathlib.Path(directory) / "test"
    backup = pathlib.Path(directory) / "Backup.swift"
    backup.write_text((root / "packages/DocumentXPC/Sources/DocumentXPC/DocumentSettingsBackup.swift").read_text().split("\npublic extension DocumentClient", 1)[0])
    subprocess.run(["xcrun", "swiftc", str(root / "packages/InAppSettings/Sources/InAppSettings/InstantPasscodeVisibility.swift"), str(backup), str(pathlib.Path(__file__).with_name("main.swift")), "-o", str(executable)], check=True)
    subprocess.run([str(executable)], check=True)
