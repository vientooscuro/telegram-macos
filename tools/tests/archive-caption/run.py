import pathlib
import subprocess
import tempfile

root = pathlib.Path(__file__).resolve().parents[3]
bridge = (root / 'submodules/telegram-ios/submodules/TelegramCore/Sources/MessageSaving/MessageSavingBridge.swift').read_text()
model = bridge[bridge.index('public enum MessageSavingKind:'):bridge.index('public struct MessageSavingBridgeSettings:')]
importer = (root / 'packages/ChatUI/Sources/ChatUI/LocalDeletedArchiveHistoryImport.swift').read_text()
start = importer.index('                    let text: String\n')
end = importer.index('                    if let existing = transaction.getMessage(id)', start)
body = importer[start:end]
placeholder_start = importer.index('                    let placeholder = ', end)
placeholder_end = importer.index('\n', placeholder_start)
placeholder_line = importer[placeholder_start:placeholder_end]
resolution_line = next(line for line in importer.splitlines() if 'let resolvesPlaceholder =' in line)
stub = '''\nstruct LocalDeletedArchiveMedia {
    static func isPlaceholderText(_ text: String, for kind: MessageSavingMediaKind) -> Bool {
        return text == "[Photo]"
    }
}
func restoredText(_ record: MessageSavingRecord, hasMedia: Bool) -> String {
    let media: Int? = hasMedia ? 1 : nil
'''
source = ('import Foundation\n' + model + stub + body + '    return text\n}\n'
          + 'func isRestoredPlaceholder(_ record: MessageSavingRecord, hasMedia: Bool) -> Bool {\n'
          + '    let media: Int? = hasMedia ? 1 : nil\n    let text = restoredText(record, hasMedia: hasMedia)\n'
          + placeholder_line + '\n    return placeholder\n}\n'
          + 'func staysPlaceholderAfterSameEvent(_ record: MessageSavingRecord) -> Bool {\n'
          + '    let text = record.text\n    let hadPlaceholder = true\n    let canReplaceText = true\n    let hasNewMedia = false\n'
          + resolution_line + '\n    return !resolvesPlaceholder\n}\n'
          + (root / 'tools/tests/archive-caption/main.swift').read_text())
with tempfile.TemporaryDirectory() as directory:
    path = pathlib.Path(directory)
    (path / 'main.swift').write_text(source)
    subprocess.run(['swiftc', str(path / 'main.swift'), '-o', str(path / 'test')], check=True)
    subprocess.run([str(path / 'test')], check=True)
