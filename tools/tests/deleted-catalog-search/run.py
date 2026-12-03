import pathlib
import subprocess
import tempfile

root = pathlib.Path(__file__).resolve().parents[3]
with tempfile.TemporaryDirectory() as build:
    source = root / 'tools/tests/local-deleted-store/TelegramCore.swift'
    subprocess.run(['swiftc', '-emit-library', '-emit-module', '-module-name', 'TelegramCore', str(source), '-emit-module-path', f'{build}/TelegramCore.swiftmodule', '-o', f'{build}/libTelegramCore.dylib'], check=True)
    subprocess.run(['swiftc', '-I', build, '-L', build, '-lTelegramCore', '-Xlinker', '-rpath', '-Xlinker', build, str(root / 'packages/ChatUI/Sources/ChatUI/DeletedCatalogSearchState.swift'), str(root / 'tools/tests/deleted-catalog-search/main.swift'), '-o', f'{build}/test'], check=True)
    subprocess.run([f'{build}/test'], check=True)
