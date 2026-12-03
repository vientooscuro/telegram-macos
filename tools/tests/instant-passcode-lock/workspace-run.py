from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3]
policy = root / 'packages/InAppSettings/Sources/InAppSettings/InstantPasscodeVisibility.swift'
probe = Path(__file__).with_name('WorkspaceProbe.swift')
with tempfile.TemporaryDirectory(prefix='instant-lock-workspace-') as directory:
    binary = Path(directory) / 'workspace-probe'
    subprocess.run(['xcrun', 'swiftc', '-parse-as-library', str(policy), str(probe), '-o', str(binary)], check=True)
    subprocess.run([str(binary)], check=True, timeout=20)
