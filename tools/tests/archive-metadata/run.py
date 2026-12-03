import pathlib
import subprocess
import tempfile

root = pathlib.Path(__file__).resolve().parents[3]
wire = root / 'packages/DocumentXPC/Sources/DocumentXPC'
parser = root / 'packages/DocumentXPC/Sources/DocumentServer/DocumentRelayArchiveParser.swift'
with tempfile.TemporaryDirectory(prefix='archive-metadata-') as directory:
    path = pathlib.Path(directory)
    text = (wire / 'DocumentTextWire.swift').read_text().split('enum DocumentTextWire {')[0]
    (path / 'TextWire.swift').write_text(text)
    (path / 'Parser.swift').write_text(parser.read_text().replace('import DocumentXPC\n', ''))
    subprocess.run(['swiftc', str(path / 'TextWire.swift'), str(wire / 'DocumentRelayArchiveMedia.swift'),
        str(wire / 'DocumentRelayArchiveMetadata.swift'), str(wire / 'DocumentRelayArchiveWire.swift'),
        str(path / 'Parser.swift'), str(pathlib.Path(__file__).parent / 'main.swift'), '-o', str(path / 'test')], check=True)
    subprocess.run([str(path / 'test')], check=True)
