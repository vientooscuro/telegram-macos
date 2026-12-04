import pathlib
import subprocess
import tempfile
root = pathlib.Path(__file__).resolve().parents[3]
sources = root / 'packages/ChatUI/Sources/ChatUI'
with tempfile.TemporaryDirectory(prefix='archive-all-coordinator-') as directory:
    binary = pathlib.Path(directory) / 'test'
    subprocess.run(['swiftc', str(sources / 'ArchiveAllPeersState.swift'), str(sources / 'ArchiveAllPeersCoordinator.swift'), str(pathlib.Path(__file__).parent / 'main.swift'), '-o', str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
