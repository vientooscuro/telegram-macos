import pathlib
import subprocess
import tempfile

root = pathlib.Path(__file__).resolve().parents[3]
source = root / 'packages/ChatUI/Sources/ChatUI/ArchiveAutomaticRestore.swift'
test = pathlib.Path(__file__).parent / 'main.swift'
with tempfile.TemporaryDirectory(prefix='archive-auto-restore-') as directory:
    output = pathlib.Path(directory) / 'test'
    subprocess.run(['swiftc', str(source), str(test), '-o', str(output)], check=True)
    subprocess.run([str(output)], check=True)
