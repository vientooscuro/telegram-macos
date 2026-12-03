import pathlib
import subprocess
import tempfile

root = pathlib.Path(__file__).resolve().parents[3]
with tempfile.TemporaryDirectory() as build:
    subprocess.run(['swiftc', str(root / 'packages/ChatUI/Sources/ChatUI/LocalArchiveImportControl.swift'), str(root / 'tools/tests/local-archive-control/main.swift'), '-o', f'{build}/test'], check=True)
    subprocess.run([f'{build}/test'], check=True)
