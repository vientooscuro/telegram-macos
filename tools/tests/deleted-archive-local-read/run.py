import pathlib
import subprocess
import tempfile

root = pathlib.Path(__file__).resolve().parents[3]
tests = root / 'tools/tests/deleted-archive-local-read'
stub = root / 'tools/tests/local-deleted-store/TelegramCore.swift'
with tempfile.TemporaryDirectory() as build:
    subprocess.run(['swiftc', '-emit-library', '-emit-module', '-module-name', 'TelegramCore', str(stub), '-emit-module-path', f'{build}/TelegramCore.swiftmodule', '-o', f'{build}/libTelegramCore.dylib'], check=True)
    subprocess.run(['swiftc', '-emit-library', '-emit-module', '-module-name', 'InAppSettings', '-I', build, '-L', build, '-lTelegramCore', str(tests / 'InAppSettings.swift'), '-emit-module-path', f'{build}/InAppSettings.swiftmodule', '-o', f'{build}/libInAppSettings.dylib'], check=True)
    subprocess.run(['swiftc', '-I', build, '-L', build, '-lTelegramCore', '-lInAppSettings', '-Xlinker', '-rpath', '-Xlinker', build, str(root / 'packages/ChatUI/Sources/ChatUI/DeletedArchiveLocalRead.swift'), str(tests / 'main.swift'), '-o', f'{build}/test'], check=True)
    subprocess.run([f'{build}/test'], check=True)
