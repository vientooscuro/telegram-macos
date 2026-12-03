import pathlib
import subprocess
import tempfile

root = pathlib.Path(__file__).resolve().parents[3]
with tempfile.TemporaryDirectory() as directory:
    executable = pathlib.Path(directory) / 'test'
    subprocess.run(['swiftc', str(root / 'packages/StoriesUI/Sources/StoriesUI/StoryProtectionPolicy.swift'), str(root / 'tools/tests/story-protection-policy/main.swift'), '-o', str(executable)], check=True)
    subprocess.run([str(executable)], check=True)
