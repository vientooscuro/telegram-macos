import pathlib
import subprocess
import tempfile

root = pathlib.Path(__file__).resolve().parents[3]
source = root / 'packages/ChatUI/Sources/ChatUI'
with tempfile.TemporaryDirectory(prefix='archive-peer-storage-') as directory:
    directory = pathlib.Path(directory)
    test = directory / 'main.swift'
    test.write_text((pathlib.Path(__file__).parent / 'storage-main.swift').read_text())
    binary = directory / 'test'
    subprocess.run(['swiftc', str(source / 'ArchiveAllPeersState.swift'), str(source / 'ArchiveAllPeersStorage.swift'), str(test), '-o', str(binary)], check=True)
    subprocess.run([str(binary), str(directory)], check=True)
