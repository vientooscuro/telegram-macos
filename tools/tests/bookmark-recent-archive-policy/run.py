from pathlib import Path
import subprocess
import tempfile
root = Path(__file__).resolve().parents[3]
source = (root / 'packages/TelegramContext/Sources/TelegramContext/ArchiveLockAppActions.swift').read_text()
start = source.index('public enum ScopedArchivePeerPolicy')
end = source.index('\npublic extension AppAction', start)
with tempfile.TemporaryDirectory() as folder:
    main = Path(folder) / 'main.swift'
    main.write_text('''import Foundation
public struct ArchiveLockSession { public enum Status { case disabled, unlocked, locked, unavailable } }
''' + source[start:end] + '''
precondition(ScopedArchivePeerPolicy.allowsBookmark(status: .unlocked, expectedGeneration: 4, currentGeneration: 4))
precondition(!ScopedArchivePeerPolicy.allowsRecent(status: .unlocked, archived: true))
precondition(!ScopedArchivePeerPolicy.allowsBookmark(status: .unlocked, expectedGeneration: 4, currentGeneration: 5))
precondition(!ScopedArchivePeerPolicy.allowsBookmark(status: .locked, expectedGeneration: 4, currentGeneration: 4))
precondition(!ScopedArchivePeerPolicy.allowsBookmark(status: .unavailable, expectedGeneration: 4, currentGeneration: 4))
precondition(ScopedArchivePeerPolicy.allowsRecent(status: .disabled, archived: true))
print("archive navigation policies passed")
''')
    subprocess.run(['xcrun', 'swift', str(main)], check=True)
