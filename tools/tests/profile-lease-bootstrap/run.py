import os
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3]
sources = root / 'packages/ApiCredentials/Sources/ApiCredentials'
here = Path(__file__).resolve().parent

with tempfile.TemporaryDirectory(prefix='synthetic-', dir=here) as directory:
    base = Path(directory)
    binary = base / 'probe'
    subprocess.run(['swiftc', str(sources / 'ProfileLifetimeLease.swift'), str(sources / 'ProfileLeaseBootstrap.swift'), str(here / 'main.swift'), '-o', str(binary)], check=True)
    group = base / 'group'
    group.mkdir(mode=0o700)

    def call(command, path=group):
        return subprocess.run([str(binary), command, str(path)], input='\n', text=True, capture_output=True, check=True).stdout.strip()

    assert call('ordinary') == 'not-required:0'
    assert call('invalid') == 'invalid-profile:0'
    assert call('bad-profile') == 'invalid-profile:0'
    assert call('recovery') == 'recovery-not-ready:0'
    assert call('hold') == 'ready'
    assert (group / '.profile-lifetime-debug-local-prod.lock').is_file()

    link = base / 'redirect'
    link.symlink_to(group, target_is_directory=True)
    assert call('hold', link) != 'ready'
    parent = base / 'unsafe-parent'
    parent.mkdir(mode=0o700)
    nested = parent / 'group'
    nested.mkdir(mode=0o700)
    parent.chmod(0o777)
    assert call('hold', nested) != 'ready'
    parent.chmod(0o700)
    subprocess.run(['/bin/chmod', '+a', 'everyone deny delete', str(parent)], check=True)
    assert call('hold', nested) == 'ready'
    subprocess.run(['/bin/chmod', '-N', str(parent)], check=True)
    subprocess.run(['/bin/chmod', '+a', 'everyone allow write', str(parent)], check=True)
    assert call('hold', nested) != 'ready'
    subprocess.run(['/bin/chmod', '-N', str(parent)], check=True)
    assert call('hold', base / 'missing') != 'ready'

    restricted = base / 'sandbox-parent'
    restricted.mkdir(mode=0o700)
    restricted_group = restricted / 'group'
    restricted_group.mkdir(mode=0o700)
    sandbox = '(version 1)(allow default)(deny file-read-data (literal "' + str(restricted) + '"))'
    result = subprocess.run(['/usr/bin/sandbox-exec', '-p', sandbox, str(binary), 'hold', str(restricted_group)], input='\n', capture_output=True, text=True, check=True)
    assert result.stdout.strip() == 'ready', result.stdout

    holder = subprocess.Popen([str(binary), 'hold', str(group)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, bufsize=1)
    assert holder.stdout.readline().strip() == 'ready'
    assert call('exclusive') == 'busy'
    holder.stdin.write('\n')
    holder.stdin.flush()
    assert holder.wait(timeout=5) == 0
    assert call('exclusive') == 'exclusive'

    main = subprocess.Popen([str(binary), 'hold-main', str(group)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, bufsize=1)
    assert main.stdout.readline().strip() == 'ready'
    assert call('hold-main') == 'busy'
    assert call('hold') == 'ready'
    main.stdin.write('\n')
    main.stdin.flush()
    assert main.wait(timeout=5) == 0
    assert call('hold-main') == 'ready'

    session = subprocess.Popen([str(binary), 'recheck', str(group)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, bufsize=1)
    assert session.stdout.readline().strip() == 'ready'
    moved = base / 'previous-group'
    group.rename(moved)
    group.mkdir(mode=0o700)
    session.stdin.write('\n')
    session.stdin.flush()
    assert session.stdout.readline().strip() != 'ready'
    assert session.wait(timeout=5) == 0

print('profile bootstrap synthetic checks passed')
