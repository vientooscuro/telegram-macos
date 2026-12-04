from pathlib import Path
import os
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3]
source = root / 'packages/ApiCredentials/Sources/ApiCredentials/ProfileLifetimeLease.swift'
test = Path(__file__).with_name('main.swift')

with tempfile.TemporaryDirectory(prefix='profile-lease-') as temporary:
    temp = Path(temporary)
    group = temp / 'group'
    group.mkdir(mode=0o700)
    executable = temp / 'probe'
    if not source.exists():
        source = temp / 'missing.swift'
        source.write_text('''
import Foundation
public final class ProfileLifetimeLease {
    public enum Mode { case shared, exclusive }
    public enum Acquisition { case acquired(ProfileLifetimeLease), busy, invalid, unavailable }
    public static func acquire(groupDirectory: Int32, profile: String, mode: Mode) -> Acquisition { .unavailable }
    public var isValid: Bool { false }
}
''')
    subprocess.run(['swiftc', str(source), str(test), '-o', str(executable)], check=True)

    def start(mode='shared', profile='debug-local-prod', directory=group, umask=None):
        setup = None if umask is None else lambda: os.umask(umask)
        process = subprocess.Popen([str(executable), str(directory), profile, mode], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, bufsize=1, preexec_fn=setup)
        result = process.stdout.readline().strip()
        return process, result

    def finish(process):
        if process.poll() is None:
            process.stdin.write('quit\n')
            process.stdin.flush()
        stdout, stderr = process.communicate(timeout=5)
        assert process.returncode == 0, (stdout, stderr)

    a, result = start()
    assert result == 'acquired', ('first shared lease', result)
    a.stdin.write('mode\n')
    a.stdin.flush()
    assert a.stdout.readline().strip() == 'shared', 'shared lease must identify its mode'
    b, result = start()
    assert result == 'acquired', ('second shared lease', result)
    c, result = start('exclusive')
    assert result == 'busy', ('exclusive must not overlap shared', result)
    finish(c)
    finish(a)
    finish(b)
    d, result = start('exclusive')
    assert result == 'acquired', ('exclusive after all shared release', result)
    d.stdin.write('mode\n')
    d.stdin.flush()
    assert d.stdout.readline().strip() == 'exclusive', 'snapshot must verify exclusive mode'
    d.stdin.write('profile\n')
    d.stdin.flush()
    assert d.stdout.readline().strip() == 'debug-local-prod', 'snapshot must verify the exact logical profile'
    other_group = temp / 'other-group'
    other_group.mkdir(mode=0o700)
    for directory, profile, mode, expected in (
        (group, 'debug-local-prod', 'exclusive', 'proved'),
        (group, 'debug-other', 'exclusive', 'denied'),
        (group, 'debug-local-prod', 'shared', 'denied'),
        (other_group, 'debug-local-prod', 'exclusive', 'denied'),
    ):
        d.stdin.write(f'proof {directory} {profile} {mode}\n')
        d.stdin.flush()
        assert d.stdout.readline().strip() == expected, ('exclusive proof', directory, profile, mode)
    e, result = start()
    assert result == 'busy', ('shared must not overlap exclusive', result)
    finish(e)
    other, result = start('exclusive', 'other')
    assert result == 'acquired', ('distinct profiles have independent leases', result)
    finish(other)
    finish(d)
    private, result = start(profile='private', umask=0o777)
    assert result == 'acquired', ('restrictive umask must not create unusable lock', result)
    finish(private)
    long_debug_profile, result = start(profile='debug-' + 'a' * 32)
    assert result == 'acquired', ('maximum valid debug profile must fit', result)
    finish(long_debug_profile)
    a, result = start()
    assert result == 'acquired', result
    a.terminate()
    a.communicate(timeout=5)
    d, result = start('exclusive')
    assert result == 'acquired', ('process termination must release lease', result)
    finish(d)

    for invalid in ('', '../escape', 'A', 'a/b', 'a' * 65):
        process, result = start(profile=invalid)
        assert result == 'invalid', ('invalid profile', invalid, result)
        finish(process)

    lock = group / '.profile-lifetime-debug-local-prod.lock'
    original = lock.stat()
    a, result = start()
    assert result == 'acquired', result
    moved = group / 'moved.lock'
    lock.rename(moved)
    lock.write_text('')
    os.chmod(lock, 0o600)
    a.stdin.write('check\n')
    a.stdin.flush()
    assert a.stdout.readline().strip() == 'invalid', 'replaced lock identity must invalidate lease'
    finish(a)
    assert moved.stat().st_ino == original.st_ino

    lock.unlink()
    lock.symlink_to(moved)
    process, result = start()
    assert result == 'invalid', ('symlink lock rejected', result)
    finish(process)
    lock.unlink()
    os.link(moved, lock)
    process, result = start()
    assert result == 'invalid', ('hardlinked lock rejected', result)
    finish(process)
    lock.unlink()
    moved.unlink()
    lock.touch(mode=0o600)
    os.chmod(lock, 0o666)
    process, result = start()
    assert result == 'invalid', ('writable lock rejected', result)
    finish(process)
    os.chmod(lock, 0o600)
    os.chmod(group, 0o777)
    process, result = start()
    assert result == 'invalid', ('writable group rejected', result)
    finish(process)
    os.chmod(group, 0o700)
    subprocess.run(['chmod', '+a', 'everyone allow write', str(group)], check=True)
    process, result = start()
    assert result == 'invalid', ('group ACL rejected', result)
    finish(process)
    subprocess.run(['chmod', '-N', str(group)], check=True)
    subprocess.run(['chmod', '+a', 'everyone allow write', str(lock)], check=True)
    process, result = start()
    assert result == 'invalid', ('lock ACL rejected', result)
    finish(process)
    subprocess.run(['chmod', '-N', str(lock)], check=True)
    link = temp / 'group-link'
    link.symlink_to(group)
    process, result = start(directory=link)
    assert result == 'bad-group', ('group symlink rejected', result)
    finish(process)

print('profile lifetime lease checks passed')
