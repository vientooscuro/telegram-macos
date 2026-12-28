import pathlib
import subprocess
import tempfile
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
from archive_wire import standalone_wire

root = pathlib.Path(__file__).resolve().parents[3]
xpc = root / 'packages/DocumentXPC/Sources'
with tempfile.TemporaryDirectory(prefix='archive-spool-parser-') as directory:
    directory = pathlib.Path(directory)
    wire = standalone_wire(xpc, 'DocumentArchivePeersSpool.swift')
    wire += (xpc / 'DocumentServer/DocumentArchivePeersSpoolParser.swift').read_text().replace('import DocumentXPC\n', '')
    (directory / 'Wire.swift').write_text(wire)
    (directory / 'main.swift').write_text((pathlib.Path(__file__).parent / 'spool-parser-main.swift').read_text())
    binary = directory / 'test'
    subprocess.run(['swiftc', str(directory / 'Wire.swift'), str(directory / 'main.swift'), '-o', str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
