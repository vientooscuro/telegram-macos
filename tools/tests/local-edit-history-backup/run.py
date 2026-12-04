import pathlib
import subprocess
import tempfile

root = pathlib.Path(__file__).resolve().parents[3]
tests = root / 'tools/tests/local-edit-history-backup'
stubs = root / 'tools/tests/local-deleted-store'
with tempfile.TemporaryDirectory() as build:
    for module, sources in [('TelegramCore', [stubs / 'TelegramCore.swift']), ('SwiftSignalKit', [stubs / 'SwiftSignalKit.swift', tests / 'Atomic.swift'])]:
        subprocess.run(['swiftc', '-emit-library', '-emit-module', '-module-name', module, *map(str, sources), '-emit-module-path', f'{build}/{module}.swiftmodule', '-o', f'{build}/lib{module}.dylib'], check=True)
    subprocess.run(['swiftc', '-I', build, '-L', build, '-lTelegramCore', '-lSwiftSignalKit', '-Xlinker', '-rpath', '-Xlinker', build, str(root / 'packages/InAppSettings/Sources/InAppSettings/LocalEditLegacyParser.swift'), str(root / 'packages/InAppSettings/Sources/InAppSettings/LocalEditHistoryDatabase.swift'), str(root / 'packages/InAppSettings/Sources/InAppSettings/LocalEditHistoryJournal.swift'), str(root / 'tools/tests/local-edit-history-backup/LegacyParserStub.swift'), str(tests / 'main.swift'), '-o', f'{build}/test'], check=True)
    subprocess.run([f'{build}/test'], check=True)
