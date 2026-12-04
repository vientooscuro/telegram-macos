import pathlib
import subprocess
import tempfile

root = pathlib.Path(__file__).resolve().parents[3]
tests = root / 'tools/tests/local-deleted-store'
with tempfile.TemporaryDirectory() as build:
    subprocess.run(['swiftc', '-emit-library', '-emit-module', '-module-name', 'TelegramCore', str(tests / 'TelegramCore.swift'), '-emit-module-path', f'{build}/TelegramCore.swiftmodule', '-o', f'{build}/libTelegramCore.dylib'], check=True)
    subprocess.run(['swiftc', '-emit-library', '-emit-module', '-module-name', 'SwiftSignalKit', str(tests / 'SwiftSignalKit.swift'), str(root / 'tools/tests/local-edit-history-backup/Atomic.swift'), '-emit-module-path', f'{build}/SwiftSignalKit.swiftmodule', '-o', f'{build}/libSwiftSignalKit.dylib'], check=True)
    subprocess.run(['swiftc', '-DDEBUG', '-I', build, '-L', build, '-lTelegramCore', '-lSwiftSignalKit', '-Xlinker', '-rpath', '-Xlinker', build, str(root / 'packages/InAppSettings/Sources/InAppSettings/LocalDeletedMessagesDatabase.swift'), str(root / 'packages/InAppSettings/Sources/InAppSettings/LocalDeletedMessagesJournal.swift'), str(root / 'packages/InAppSettings/Sources/InAppSettings/LocalEditLegacyParser.swift'), str(root / 'packages/InAppSettings/Sources/InAppSettings/LocalEditHistoryDatabase.swift'), str(root / 'packages/InAppSettings/Sources/InAppSettings/LocalEditHistoryJournal.swift'), str(root / 'packages/InAppSettings/Sources/InAppSettings/LocalMessageBackupExporter.swift'), str(root / 'packages/InAppSettings/Sources/InAppSettings/LocalMessageRestoreStage.swift'), str(root / 'packages/InAppSettings/Sources/InAppSettings/LocalMessageRestoreAccessGate.swift'), str(root / 'packages/InAppSettings/Sources/InAppSettings/LocalMessageRestoreRecovery.swift'), str(root / 'tools/tests/local-edit-history-backup/LegacyParserStub.swift'), str(tests / 'main.swift'), '-o', f'{build}/test'], check=True)
    subprocess.run([f'{build}/test'], check=True)
