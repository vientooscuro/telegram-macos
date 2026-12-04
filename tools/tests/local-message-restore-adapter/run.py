import pathlib
import subprocess
import tempfile

root = pathlib.Path(__file__).resolve().parents[3]
tests = root / 'tools/tests/local-message-restore-adapter'
with tempfile.TemporaryDirectory() as build:
    common = ['-I', build, '-L', build, '-Xlinker', '-rpath', '-Xlinker', build]
    for module, deps in [('TelegramCore', []), ('InAppSettings', ['-lTelegramCore']), ('DocumentXPC', [])]:
        subprocess.run(['swiftc', '-emit-library', '-emit-module', '-module-name', module, *common, *deps, str(tests / f'{module}.swift'), '-emit-module-path', f'{build}/{module}.swiftmodule', '-o', f'{build}/lib{module}.dylib'], check=True)
    adapter = root / 'packages/ChatUI/Sources/ChatUI/LocalMessageArchivePageAdapter.swift'
    subprocess.run(['swiftc', *common, '-lTelegramCore', '-lInAppSettings', '-lDocumentXPC', str(adapter), str(root / 'packages/ChatUI/Sources/ChatUI/LocalMessageArchivePaths.swift'), str(tests / 'main.swift'), '-o', f'{build}/test'], check=True)
    subprocess.run([f'{build}/test'], check=True)
