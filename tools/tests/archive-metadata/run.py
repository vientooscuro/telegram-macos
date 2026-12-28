import pathlib
import subprocess
import tempfile
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
from archive_wire import standalone_wire


root = pathlib.Path(__file__).resolve().parents[3]
wire = root / 'packages/DocumentXPC/Sources/DocumentXPC'
parser = root / 'packages/DocumentXPC/Sources/DocumentServer/DocumentRelayArchiveParser.swift'
with tempfile.TemporaryDirectory(prefix='archive-metadata-') as directory:
    path = pathlib.Path(directory)
    text = standalone_wire(wire.parent, 'DocumentRelayArchiveWire.swift')
    (path / 'TextWire.swift').write_text(text)
    (path / 'Parser.swift').write_text(parser.read_text().replace('import DocumentXPC\n', ''))
    subprocess.run(['swiftc', str(path / 'TextWire.swift'), str(wire / 'DocumentRelayArchiveMedia.swift'),
        str(wire / 'DocumentRelayArchiveMetadata.swift'),
        str(path / 'Parser.swift'), str(pathlib.Path(__file__).parent / 'main.swift'), '-o', str(path / 'test')], check=True)
    subprocess.run([str(path / 'test')], check=True)
