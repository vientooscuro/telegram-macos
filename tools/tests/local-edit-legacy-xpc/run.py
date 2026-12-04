import pathlib
import subprocess
import tempfile

root = pathlib.Path(__file__).resolve().parents[3]
tests = root / 'tools/tests/local-edit-legacy-xpc'
xpc = root / 'packages/DocumentXPC/Sources'
with tempfile.TemporaryDirectory() as build:
    subprocess.run(['swiftc', '-emit-library', '-emit-module', '-module-name', 'DocumentXPC', str(tests / 'DocumentXPCStub.swift'), str(xpc / 'DocumentXPC/DocumentSavedMessagesBackup.swift'), '-emit-module-path', f'{build}/DocumentXPC.swiftmodule', '-o', f'{build}/libDocumentXPC.dylib'], check=True)
    subprocess.run(['swiftc', '-I', build, '-L', build, '-lDocumentXPC', '-Xlinker', '-rpath', '-Xlinker', build, str(xpc / 'DocumentServer/DocumentSavedMessagesBackupParser.swift'), str(xpc / 'DocumentServer/DocumentSavedMessagesFileParser.swift'), str(tests / 'main.swift'), '-o', f'{build}/test'], check=True)
    subprocess.run([f'{build}/test'], check=True)
