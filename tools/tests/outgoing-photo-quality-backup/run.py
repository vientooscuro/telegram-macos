from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3]
model = (root / "packages/DocumentXPC/Sources/DocumentXPC/DocumentSettingsBackup.swift").read_text()
model = model.split("public extension DocumentClient", 1)[0]
parser = (root / "packages/DocumentXPC/Sources/DocumentServer/DocumentSettingsBackupParser.swift").read_text()
parser = parser.replace("import DocumentXPC\n", "")
preview = (root / "packages/SettingsUI/Sources/SettingsUI/SettingsBackupPreviewFields.swift").read_text()
preview = preview.replace("import DocumentXPC\n", "")
with tempfile.TemporaryDirectory() as directory:
    directory = Path(directory)
    (directory / "Model.swift").write_text(model + "\n" + parser + "\n" + preview)
    (directory / "main.swift").write_text((root / "tools/tests/outgoing-photo-quality-backup/main.swift").read_text())
    subprocess.run(["swiftc", str(directory / "Model.swift"), str(directory / "main.swift"), "-o", str(directory / "test")], check=True)
    subprocess.run([str(directory / "test")], check=True)
