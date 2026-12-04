import pathlib
import subprocess
import tempfile

root = pathlib.Path(__file__).resolve().parents[3]
tests = root / 'tools/tests/local-message-restore-stage'
stubs = root / 'tools/tests/local-deleted-store'
with tempfile.TemporaryDirectory() as build:
    subprocess.run(['swiftc', '-emit-library', '-emit-module', '-module-name', 'TelegramCore', str(stubs / 'TelegramCore.swift'), '-emit-module-path', f'{build}/TelegramCore.swiftmodule', '-o', f'{build}/libTelegramCore.dylib'], check=True)
    subprocess.run(['swiftc', '-I', build, '-L', build, '-lTelegramCore', '-Xlinker', '-rpath', '-Xlinker', build, str(root / 'packages/InAppSettings/Sources/InAppSettings/LocalMessageRestoreStage.swift'), str(tests / 'main.swift'), '-o', f'{build}/test'], check=True)
    subprocess.run([f'{build}/test'], check=True)
