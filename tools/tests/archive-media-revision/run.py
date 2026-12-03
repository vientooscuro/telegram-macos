import pathlib
import subprocess
import tempfile

root = pathlib.Path(__file__).resolve().parents[3]
wire = root / 'packages/DocumentXPC/Sources/DocumentXPC'
parser = root / 'packages/DocumentXPC/Sources/DocumentServer/DocumentRelayArchiveParser.swift'
with tempfile.TemporaryDirectory(prefix='archive-keyset-') as directory:
    path = pathlib.Path(directory)
    text = (wire / 'DocumentTextWire.swift').read_text().split('enum DocumentTextWire {')[0]
    (path / 'TextWire.swift').write_text(text)
    (path / 'Parser.swift').write_text(parser.read_text().replace('import DocumentXPC\n', ''))
    source = (root / 'packages/ChatUI/Sources/ChatUI/DeletedArchiveLoomLibrary.swift').read_text()
    pagination = source[source.index('    struct Pagination {'):source.index('    struct Snapshot {')]
    (path / 'Pagination.swift').write_text('import Foundation\nenum DeletedArchiveLoomLibrary {\n    static func needsCursorReset(previous: Data?, current: Data) -> Bool { previous != nil && previous != current }\n' + pagination + '}\n')
    subprocess.run(['swiftc', str(path / 'TextWire.swift'), str(wire / 'DocumentRelayArchiveMedia.swift'),
        str(wire / 'DocumentRelayArchiveMetadata.swift'), str(wire / 'DocumentRelayArchiveWire.swift'), str(wire / 'DocumentRelayArchiveRequest.swift'), str(path / 'Parser.swift'), str(path / 'Pagination.swift'),
        str(pathlib.Path(__file__).parent / 'main.swift'), '-o', str(path / 'test')], check=True)
    subprocess.run([str(path / 'test')], check=True)
