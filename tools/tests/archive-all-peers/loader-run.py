import pathlib
import subprocess
import tempfile

root = pathlib.Path(__file__).resolve().parents[3]
sources = root / 'packages/ChatUI/Sources/ChatUI'
with tempfile.TemporaryDirectory(prefix='archive-peer-loader-') as directory:
    directory = pathlib.Path(directory)
    loader = directory / 'Loader.swift'
    loader.write_text((sources / 'ArchiveAllPeersLoader.swift').read_text().replace('import DocumentXPC\n', ''))
    main = directory / 'main.swift'
    main.write_text((pathlib.Path(__file__).parent / 'loader-main.swift').read_text())
    stubs = directory / 'Stubs.swift'
    stubs.write_text((pathlib.Path(__file__).parent / 'loader-stubs.swift').read_text())
    binary = directory / 'test'
    subprocess.run(['swiftc', str(sources / 'ArchiveAllPeersState.swift'), str(sources / 'ArchiveAllPeersStorage.swift'), str(loader), str(stubs), str(main), '-o', str(binary)], check=True)
    subprocess.run([str(binary), str(directory)], check=True)
