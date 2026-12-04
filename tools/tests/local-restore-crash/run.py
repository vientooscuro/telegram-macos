import pathlib
import subprocess
import tempfile

root = pathlib.Path(__file__).resolve().parents[3]
tests = root / 'tools/tests/local-deleted-store'
with tempfile.TemporaryDirectory() as build:
    for module, sources in [('TelegramCore', [tests / 'TelegramCore.swift']), ('SwiftSignalKit', [tests / 'SwiftSignalKit.swift', root / 'tools/tests/local-edit-history-backup/Atomic.swift'])]:
        subprocess.run(['swiftc', '-emit-library', '-emit-module', '-module-name', module, *map(str, sources), '-emit-module-path', f'{build}/{module}.swiftmodule', '-o', f'{build}/lib{module}.dylib'], check=True)
    source = root / 'packages/InAppSettings/Sources/InAppSettings'
    files = ['LocalDeletedMessagesDatabase.swift', 'LocalDeletedMessagesJournal.swift', 'LocalEditLegacyParser.swift', 'LocalEditHistoryDatabase.swift', 'LocalEditHistoryJournal.swift', 'LocalMessageRestoreStage.swift', 'LocalMessageRestoreAccessGate.swift', 'LocalMessageRestoreRecovery.swift']
    subprocess.run(['swiftc', '-DDEBUG', '-I', build, '-L', build, '-lTelegramCore', '-lSwiftSignalKit', '-Xlinker', '-rpath', '-Xlinker', build, *map(str, (source / f for f in files)), str(root / 'tools/tests/local-edit-history-backup/LegacyParserStub.swift'), str(root / 'tools/tests/local-restore-crash/main.swift'), '-o', f'{build}/test'], check=True)
    storage = f'{build}/storage'
    assert subprocess.run([f'{build}/test', 'before', storage]).returncode == 42
    assert subprocess.run([f'{build}/test', 'after', storage]).returncode == 43
    subprocess.run([f'{build}/test', 'verify', storage], check=True)
