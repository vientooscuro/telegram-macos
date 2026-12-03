from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3]
sources = root / 'packages/TelegramContext/Sources/TelegramContext'
signals = Path('/Users/vientooscuro/SyncFolder/iOS_projects/Telegram-iOS/submodules/SSignalKit/SwiftSignalKit/Source')
with tempfile.TemporaryDirectory() as d:
    output = Path(d)
    files = []
    for name in ('RecentChatsAccessPolicy.swift', 'RecentChatsAppActions.swift', 'RecentChatsAccessScope.swift'):
        text = (sources / name).read_text()
        for module in ('InAppSettings', 'Postbox', 'SwiftSignalKit', 'TelegramCore'):
            text = text.replace('import ' + module + '\n', '')
        text = text.replace('public ', '')
        target = output / name
        target.write_text(text)
        files.append(str(target))
    sequencer = (root / 'packages/ChatUI/Sources/ChatUI/RecentChatRecordSequencer.swift').read_text().replace('import SwiftSignalKit\n', '')
    (output / 'RecentChatRecordSequencer.swift').write_text(sequencer)
    files.append(str(output / 'RecentChatRecordSequencer.swift'))
    archive = (sources / 'ArchiveLockAppActions.swift').read_text()
    guarded = archive[archive.index('public extension AppAction where Input == (PeerId, () -> Bool, () -> Void)'):].replace('public ', '')
    (output / 'GuardedArchive.swift').write_text(guarded)
    files.append(str(output / 'GuardedArchive.swift'))
    (output / 'main.swift').write_text((Path(__file__).parent / 'scope-main.swift').read_text())
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', *map(str, sorted(signals.glob('*.swift'))), str(sources / 'RecentChatsEpoch.swift'), *files, str(output / 'main.swift'), '-o', str(output / 'test')], check=True)
    subprocess.run([str(output / 'test')], check=True)
