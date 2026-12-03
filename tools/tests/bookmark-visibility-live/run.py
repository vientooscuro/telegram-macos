from pathlib import Path
import subprocess
import tempfile
root = Path(__file__).resolve().parents[3]
source = Path('/Users/vientooscuro/SyncFolder/iOS_projects/Telegram-iOS/submodules/SSignalKit/SwiftSignalKit/Source')
with tempfile.TemporaryDirectory() as folder:
    out = Path(folder)
    text = (root / 'packages/ChatUI/Sources/ChatUI/BookmarkAccessScope.swift').read_text()
    for name in ('HiddenChats', 'InAppSettings', 'Postbox', 'SwiftSignalKit', 'TelegramContext', 'TelegramCore'):
        text = text.replace('import ' + name + '\n', '')
    (out / 'Scope.swift').write_text(text)
    context = (root / 'packages/HiddenChats/Sources/HiddenChats/HiddenChatsContext.swift').read_text()
    start = context.index('    public var visibilityWhenLoaded:')
    end = context.index('    public var currentWhenLoaded:', start)
    live = context[start:end].replace('    public var visibilityWhenLoaded:', '    var visibilityWhenLoaded:')
    test = (root / 'tools/tests/bookmark-visibility-live/main.swift').read_text().replace('    VISIBILITY_WHEN_LOADED', live)
    (out / 'main.swift').write_text(test)
    files = sorted(source.glob('*.swift'))
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', *map(str, files), str(root / 'packages/ChatUI/Sources/ChatUI/BookmarkAccessEpoch.swift'), str(root / 'packages/ChatUI/Sources/ChatUI/BookmarkNavigationToken.swift'), str(root / 'packages/ChatUI/Sources/ChatUI/BookmarkEditorToken.swift'), str(out / 'Scope.swift'), str(out / 'main.swift'), '-o', str(out / 'test')], check=True)
    subprocess.run([str(out / 'test')], check=True)
