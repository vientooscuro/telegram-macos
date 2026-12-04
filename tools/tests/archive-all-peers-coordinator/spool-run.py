import pathlib
import subprocess
import tempfile
root = pathlib.Path(__file__).resolve().parents[3]
sources = root / 'packages/ChatUI/Sources/ChatUI'
with tempfile.TemporaryDirectory(prefix='archive-peer-spool-') as directory:
    directory = pathlib.Path(directory)
    main = directory / 'main.swift'
    main.write_text((pathlib.Path(__file__).parent / 'spool-main.swift').read_text())
    binary = directory / 'test'
    subprocess.run(['swiftc', *(str(sources / name) for name in ('ArchiveAllPeersState.swift', 'ArchiveAllPeersStorage.swift', 'ArchiveAllPeersSpool.swift')), str(main), '-o', str(binary)], check=True)
    subprocess.run([str(binary), str(directory)], check=True)
