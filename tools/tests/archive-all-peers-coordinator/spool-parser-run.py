import pathlib
import subprocess
import tempfile
root = pathlib.Path(__file__).resolve().parents[3]
xpc = root / 'packages/DocumentXPC/Sources'
with tempfile.TemporaryDirectory(prefix='archive-spool-parser-') as directory:
    directory = pathlib.Path(directory)
    wire = (xpc / 'DocumentXPC/DocumentTextWire.swift').read_text().split('enum DocumentTextWire {')[0]
    wire += (xpc / 'DocumentXPC/DocumentArchivePeersSpool.swift').read_text().split('public extension DocumentClient {')[0]
    wire += (xpc / 'DocumentServer/DocumentArchivePeersSpoolParser.swift').read_text().replace('import DocumentXPC\n', '')
    (directory / 'Wire.swift').write_text(wire)
    (directory / 'main.swift').write_text((pathlib.Path(__file__).parent / 'spool-parser-main.swift').read_text())
    binary = directory / 'test'
    subprocess.run(['swiftc', str(directory / 'Wire.swift'), str(directory / 'main.swift'), '-o', str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
