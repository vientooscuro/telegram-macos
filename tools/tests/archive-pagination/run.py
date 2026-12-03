import pathlib
import subprocess
import tempfile

root = pathlib.Path(__file__).resolve().parents[3]
source = (root / 'packages/ChatUI/Sources/ChatUI/DeletedArchiveLoomLibrary.swift').read_text()
start = source.index('    struct RunControl {')
end = source.index('    final class SessionStore', start)
control = source[start:end]
wire = (root / 'packages/DocumentXPC/Sources/DocumentXPC/DocumentRelayArchiveWire.swift').read_text()
start = wire.index('public struct DocumentRelayArchiveCursor: Equatable {')
end = wire.index('public enum DocumentRelayArchiveWire {', start)
page = wire[start:end]
test = (pathlib.Path(__file__).parent / 'main.swift').read_text()
with tempfile.TemporaryDirectory(prefix='archive-pagination-') as directory:
    path = pathlib.Path(directory)
    (path / 'Control.swift').write_text('enum DeletedArchiveLoomLibrary {\n' + control + '}\n')
    (path / 'Wire.swift').write_text('public struct DocumentRelayArchiveMessage: Equatable {}\n' +
        'public enum DocumentRelayArchiveWire { public static let maximumOffset = Int(Int32.max); public static let maximumMessages = 200 }\n' + page)
    (path / 'main.swift').write_text(test)
    subprocess.run(['swiftc', str(path / 'Control.swift'), str(path / 'Wire.swift'), str(path / 'main.swift'), '-o', str(path / 'test')], check=True)
    subprocess.run([str(path / 'test')], check=True)
