from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3]
client = (root / 'packages/DocumentXPC/Sources/DocumentXPC/DocumentRelayArchiveClient.swift').read_text()
media = (root / 'packages/DocumentXPC/Sources/DocumentXPC/DocumentRelayArchiveMediaLoader.swift').read_text()
ui = (root / 'packages/ChatUI/Sources/ChatUI/DeletedArchiveLoomLibrary.swift').read_text()
failure = client[client.index('public enum DocumentRelayArchiveFailure'):client.index('public struct DeletedArchiveRelayClient')]
loader = client[client.index('final class DocumentRelayArchiveLoader'):]
media = media.replace('fileprivate init(url: URL)', 'init(url: URL)', 1).replace('private init(mediaFile:', 'init(mediaFile:', 1)
finish = ui[ui.index('        private func finishBackground'):ui.index('        func attachBackground()', ui.index('        private func finishBackground'))]
publish = ui[ui.index('        private func publish(status: String)'):ui.index('            var localIds =', ui.index('        private func publish(status: String)'))]
publish = publish.replace('private func publish', 'func publish', 1) + '        }\n'
stub = '''
import Foundation
final class DocumentCancellation { func install(_ f: @escaping () -> Void) {} }
enum DocumentRelayArchiveWire { static let maximumInputBytes = 1024 }
enum DocumentRelayArchivePeersErrorWire { static let maximumInputBytes = 1024 }
struct DocumentRelayArchiveMedia { let fileExtension: String; let size: Int64 }
'''
with tempfile.TemporaryDirectory(prefix='relay-archive-status-') as directory:
    path = Path(directory)
    (path / 'Loader.swift').write_text(stub + failure + loader)
    (path / 'MediaLoader.swift').write_text(media)
    (path / 'Background.swift').write_text('final class Background {\nvar status = ""\nvar backgroundCompletion: ((Bool) -> Void)?\ninit(_ completion: @escaping (Bool) -> Void) { backgroundCompletion = completion }\n' + finish + publish + '}\n')
    (path / 'main.swift').write_text((Path(__file__).parent / 'main.swift').read_text())
    subprocess.run(['swiftc', str(path / 'Loader.swift'), str(path / 'MediaLoader.swift'), str(path / 'Background.swift'), str(path / 'main.swift'), '-o', str(path / 'test')], check=True)
    subprocess.run([str(path / 'test')], check=True)
