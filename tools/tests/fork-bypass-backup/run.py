import pathlib
import subprocess
import tempfile

root = pathlib.Path(__file__).resolve().parents[3]
tests = root / 'tools/tests/fork-bypass-backup'
with tempfile.TemporaryDirectory() as build:
    subprocess.run(['swiftc', '-emit-library', '-emit-module', '-module-name', 'DocumentXPC', str(root / 'packages/DocumentXPC/Sources/DocumentXPC/DocumentSettingsBackup.swift'), str(tests / 'Stub.swift'), '-emit-module-path', f'{build}/DocumentXPC.swiftmodule', '-o', f'{build}/libDocumentXPC.dylib'], check=True)
    subprocess.run(['swiftc', '-I', build, '-L', build, '-lDocumentXPC', '-Xlinker', '-rpath', '-Xlinker', build, str(root / 'packages/DocumentXPC/Sources/DocumentServer/DocumentSettingsBackupParser.swift'), str(tests / 'main.swift'), '-o', f'{build}/test'], check=True)
    subprocess.run([f'{build}/test'], check=True)
