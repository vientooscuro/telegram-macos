import fcntl
import os
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile

root = Path(os.environ.get('PROFILE_BOOTSTRAP_INDEX_REPO', Path(__file__).resolve().parents[3])).resolve()
source_path = 'packages/ApiCredentials/Sources/ApiCredentials/Config.swift'
configuration_path = 'packages/ApiCredentials/Sources/ApiCredentials/Configuration.swift'

def index_source(path):
    return subprocess.check_output(['git', 'show', ':' + path], cwd=root, text=True)

source = index_source(source_path)
for name in ('apiHash', 'bundleId', 'teamId'):
    pattern = r'(public static var ' + name + r'\s*:\s*String\s*\{\s*return\s*)(?:ProcessInfo\.processInfo\.environment\["TELEGRAM_API_HASH"\] \?\? )?"([^"\n]*)"(\s*\})'
    original = re.search(pattern, source)
    if original is None:
        raise SystemExit('Could not sanitize synthetic build input')
    value = original.group(2)
    source, count = re.subn(pattern, r'\1"synthetic"\3', source)
    if count != 1 or (value and value != 'synthetic' and value in source):
        raise SystemExit('Could not sanitize synthetic build input')
source, count = re.subn(r'(public static var apiId\s*:\s*Int32\s*\{\s*return\s*)[^\n}]+', r'\g<1>1', source)
if count != 1:
    raise SystemExit('Could not sanitize synthetic build input')
needle = 'FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)'
if source.count(needle) != 1:
    raise SystemExit('App Group adapter has changed; review test fixture')
source = source.replace(needle, 'SyntheticGroup.url')
configuration = index_source(configuration_path)

cases = [
    ('DEBUG', None, None, {}, 'unconfigured', '', 'debug', 'debug', False),
    ('DEBUG', None, 'local-prod', {}, 'environment:local-prod', 'local-prod', 'debug-local-prod', 'debug-local-prod', False),
    ('DEBUG', None, '../bad', {}, 'unconfigured', '', 'debug', 'debug', False),
    ('DEBUG', 'local-prod', None, {}, 'pinned:local-prod', 'local-prod', 'debug-local-prod', 'debug-local-prod', False),
    ('DEBUG', 'local-prod', '', {}, 'pinned:local-prod', 'local-prod', 'debug-local-prod', 'debug-local-prod', False),
    ('DEBUG', 'local-prod', 'local-prod', {}, 'pinned:local-prod', 'local-prod', 'debug-local-prod', 'debug-local-prod', False),
    ('DEBUG', 'local-prod', 'other', {}, 'invalid', '', '!invalid-bootstrap-profile!', '!invalid-bootstrap-profile!', False),
    ('DEBUG', '../bad', None, {}, 'invalid', '', '!invalid-bootstrap-profile!', '!invalid-bootstrap-profile!', False),
    ('DEBUG', 7, None, {}, 'invalid', '', '!invalid-bootstrap-profile!', '!invalid-bootstrap-profile!', False),
    ('STABLE', 'local-prod', 'other', {}, 'unconfigured', '', 'stable', '', False),
    ('STABLE', None, None, {'TELEGRAM_RECOVERY_PROFILE': ''}, 'invalid', '', '!invalid-bootstrap-profile!', '!invalid-bootstrap-profile!', True),
    ('DEBUG', 'local-prod', None, {'TELEGRAM_RECOVERY_NAMESPACE': 'synthetic'}, 'invalid', '', '!invalid-bootstrap-profile!', '!invalid-bootstrap-profile!', True),
]

with tempfile.TemporaryDirectory(prefix='profile-bootstrap-index-') as directory:
    base = Path(directory)
    (base / 'Config.swift').write_text(source)
    (base / 'Configuration.swift').write_text(configuration)
    (base / 'main.swift').write_text(Path(__file__).with_name('main.swift').read_text())
    bundle = base / 'Synthetic.app' / 'Contents'
    executable = bundle / 'MacOS' / 'Synthetic'
    executable.parent.mkdir(parents=True)
    subprocess.run(['swiftc', str(base / 'Config.swift'), str(base / 'Configuration.swift'), str(base / 'main.swift'), '-o', str(executable)], check=True)

    def invoke(info, env, extra=None):
        (bundle / 'Info.plist').write_bytes(plistlib.dumps(info))
        process_env = os.environ.copy()
        for key in list(process_env):
            if key.startswith('TEST_') or key == 'TG_ISOLATED_PROFILE':
                process_env.pop(key)
        if env is not None:
            process_env['TG_ISOLATED_PROFILE'] = env
        if extra:
            process_env.update(extra)
        result = subprocess.run([str(executable)], env=process_env, capture_output=True, text=True)
        if result.returncode:
            raise AssertionError(f'synthetic fixture failed with exit {result.returncode}: {result.stderr}')

    for bundle_type in ('APPL', 'XPC!'):
        for source_name, pin, env, recovery, status, profile, prefix, scope, requested in cases:
            info = {'CFBundleIdentifier': 'synthetic.test', 'CFBundleExecutable': 'Synthetic', 'CFBundlePackageType': bundle_type, 'SOURCE': source_name, **recovery}
            if pin is not None:
                info['TELEGRAM_BOOTSTRAP_PROFILE'] = pin
            invoke(info, env, {'TEST_STATUS': status, 'TEST_PROFILE': profile, 'TEST_PREFIX': prefix, 'TEST_SCOPE': scope, 'TEST_RECOVERY': str(requested).lower()})

    group = base / 'group'
    group.mkdir()
    selected = group / 'debug-local-prod'
    info = {'CFBundleIdentifier': 'synthetic.test', 'CFBundleExecutable': 'Synthetic', 'SOURCE': 'DEBUG', 'TELEGRAM_BOOTSTRAP_PROFILE': 'local-prod'}
    extra = {'TEST_STATUS': 'pinned:local-prod', 'TEST_PROFILE': 'local-prod', 'TEST_PREFIX': 'debug-local-prod', 'TEST_SCOPE': 'debug-local-prod', 'TEST_GROUP': str(group), 'TEST_ROOT': ''}
    invoke(info, None, extra)
    assert not selected.exists()
    selected.mkdir()
    extra['TEST_ROOT'] = str(selected)
    invoke(info, None, extra)
    selected.chmod(0o777)
    extra['TEST_ROOT'] = ''
    invoke(info, None, extra)
    selected.chmod(0o700)
    selected.rename(group / 'original')
    selected.symlink_to(group / 'original', target_is_directory=True)
    invoke(info, None, extra)

    migration = base / 'migration'
    migration.mkdir()
    lifetime_lock = migration / '.profile-lifetime-local-prod.lock'
    lifetime_lock.touch(mode=0o600)
    second_lock = migration / '.profile-lifetime-stable.lock'
    second_lock.touch(mode=0o600)
    second_inode = second_lock.stat().st_ino
    (migration / 'legacy-item').write_text('synthetic')
    descriptor = os.open(lifetime_lock, os.O_RDWR)
    try:
        fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
        inode = os.fstat(descriptor).st_ino
        info = {'CFBundleIdentifier': 'synthetic.test', 'CFBundleExecutable': 'Synthetic', 'SOURCE': 'STABLE'}
        extra = {'TEST_STATUS': 'unconfigured', 'TEST_PROFILE': '', 'TEST_PREFIX': 'stable', 'TEST_SCOPE': '', 'TEST_GROUP': str(migration), 'TEST_MIGRATE': '1'}
        invoke(info, None, extra)
        assert lifetime_lock.stat().st_ino == inode
        assert second_lock.stat().st_ino == second_inode
        assert not (migration / 'stable' / lifetime_lock.name).exists()
        assert (migration / 'stable' / 'legacy-item').read_text() == 'synthetic'
        probe = subprocess.run(['python3', '-c', 'import fcntl,os,sys; fd=os.open(sys.argv[1],os.O_RDWR); fcntl.flock(fd,fcntl.LOCK_EX|fcntl.LOCK_NB)', str(lifetime_lock)], capture_output=True)
        assert probe.returncode != 0
        (migration / 'remaining-item').write_text('synthetic')
        invoke(info, None, extra)
        assert (migration / 'remaining-item').exists()
    finally:
        os.close(descriptor)

print(f'Passed {len(cases) * 2} bootstrap cases, pinned-directory checks and migration lock checks')
