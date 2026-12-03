from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3]
model = (root / "packages/DocumentXPC/Sources/DocumentXPC/DocumentSettingsBackup.swift").read_text().split("public extension DocumentClient", 1)[0]
parser = (root / "packages/DocumentXPC/Sources/DocumentServer/DocumentSettingsBackupParser.swift").read_text().replace("import DocumentXPC\n", "")
with tempfile.TemporaryDirectory() as directory:
    folder = Path(directory)
    (folder / "Model.swift").write_text(model + "\n" + parser)
    (folder / "main.swift").write_text((Path(__file__).parent / "main.swift").read_text())
    output = str(folder / "test")
    subprocess.run(["swiftc", str(folder / "Model.swift"), str(folder / "main.swift"), "-o", output], check=True)
    subprocess.run([output], check=True)
