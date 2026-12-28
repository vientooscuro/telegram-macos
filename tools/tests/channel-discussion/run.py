from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3]
with tempfile.TemporaryDirectory() as temporary:
    folder = Path(temporary)
    output = folder / "policy"
    subprocess.run(["swiftc", str(root / "packages/ChatInputPanel/Sources/ChatInputPanel/ChannelDiscussionPolicy.swift"), str(root / "tools/tests/channel-discussion/main.swift"), "-o", str(output)], check=True)
    subprocess.run([str(output)], check=True)
    model = (root / "packages/DocumentXPC/Sources/DocumentXPC/DocumentSettingsBackup.swift").read_text().split("public extension DocumentClient", 1)[0]
    parser = (root / "packages/DocumentXPC/Sources/DocumentServer/DocumentSettingsBackupParser.swift").read_text().replace("import DocumentXPC\n", "")
    (folder / "Model.swift").write_text(model + "\n" + parser)
    (folder / "main.swift").write_text((root / "tools/tests/channel-discussion/backup.swift").read_text())
    subprocess.run(["swiftc", str(folder / "Model.swift"), str(folder / "main.swift"), "-o", str(output)], check=True)
    subprocess.run([str(output)], check=True)
