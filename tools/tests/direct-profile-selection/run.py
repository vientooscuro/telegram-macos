import os
from pathlib import Path
import plistlib
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3]
sources = root / 'packages/ApiCredentials/Sources/ApiCredentials'
invalid = '!invalid-bootstrap-profile!'
cases = [
    ('STABLE', 'local-prod', None, 'pinned:local-prod', 'local-prod', 'debug-local-prod', 'debug-local-prod'),
    ('STABLE', '', None, 'unconfigured', '', 'stable', ''),
    ('STABLE', '../escape', None, 'invalid', '', invalid, invalid),
    ('STABLE', 7, None, 'invalid', '', invalid, invalid),
    ('STABLE', 'local-prod', 'other', 'invalid', '', invalid, invalid),
    ('DEBUG', 'local-prod', None, 'invalid', '', invalid, invalid),
]
with tempfile.TemporaryDirectory(prefix='direct-profile-selection-') as tmp:
    bundle = Path(tmp) / 'Fixture.app' / 'Contents'
    binary = bundle / 'MacOS' / 'Fixture'
    binary.parent.mkdir(parents=True)
    subprocess.run(['swiftc', str(sources / 'Config.swift'), str(sources / 'Configuration.swift'), str(Path(__file__).with_name('main.swift')), '-o', str(binary)], check=True)
    for kind in ('APPL', 'XPC!'):
        for source, direct, profile_env, status, profile, prefix, scope in cases:
            info = {'CFBundleIdentifier': 'org.synthetic.fixture', 'CFBundleExecutable': 'Fixture', 'CFBundlePackageType': kind, 'SOURCE': source, 'TELEGRAM_RELEASE_PROFILE': direct}
            (bundle / 'Info.plist').write_bytes(plistlib.dumps(info))
            env = os.environ.copy()
            env.pop('TG_ISOLATED_PROFILE', None)
            if profile_env is not None:
                env['TG_ISOLATED_PROFILE'] = profile_env
            env.update(TEST_STATUS=status, TEST_PROFILE=profile, TEST_PREFIX=prefix, TEST_SCOPE=scope)
            subprocess.run([str(binary)], env=env, check=True)
for path in ('Telegram-Mac/Info.plist', 'TelegramShare/Info.plist'):
    with (root / path).open('rb') as f:
        assert plistlib.load(f)['TELEGRAM_RELEASE_PROFILE'] == '$(TELEGRAM_RELEASE_PROFILE)'
print('direct profile selection synthetic checks passed')
