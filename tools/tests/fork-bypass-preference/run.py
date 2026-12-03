import pathlib
import subprocess
import tempfile

root = pathlib.Path(__file__).resolve().parents[3]
tests = root / 'tools/tests/fork-bypass-preference'
with tempfile.TemporaryDirectory() as build:
    for module in ('TelegramCore', 'SwiftSignalKit'):
        subprocess.run(['swiftc', '-emit-library', '-emit-module', '-module-name', module, str(tests / (module + '.swift')), '-emit-module-path', f'{build}/{module}.swiftmodule', '-o', f'{build}/lib{module}.dylib'], check=True)
    subprocess.run(['swiftc', '-I', build, '-L', build, '-lTelegramCore', '-lSwiftSignalKit', '-Xlinker', '-rpath', '-Xlinker', build, str(root / 'packages/InAppSettings/Sources/InAppSettings/ForkBypassPreference.swift'), str(tests / 'main.swift'), '-o', f'{build}/test'], check=True)
    subprocess.run([f'{build}/test'], check=True)
