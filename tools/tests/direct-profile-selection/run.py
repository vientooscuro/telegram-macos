import json
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3]
sources = root / 'packages/ApiCredentials/Sources/ApiCredentials'
invalid = '!invalid-bootstrap-profile!'
project = json.loads(subprocess.check_output(['plutil', '-convert', 'json', '-o', '-', str(root / 'Telegram.xcodeproj/project.pbxproj')]))
objects = project['objects']
target = next(value for value in objects.values() if value.get('isa') == 'PBXNativeTarget' and value.get('name') == 'Telegram')
configurations = objects[target['buildConfigurationList']]['buildConfigurations']
release = next(objects[ref]['buildSettings'] for ref in configurations if objects[ref]['name'] == 'Release')
app_group = release['DEVELOPMENT_TEAM'] + '.' + release['PRODUCT_BUNDLE_IDENTIFIER']
for name in ('Telegram-Mac/Telegram-Mac.entitlements', 'Telegram-Mac/Telegram-Sandbox.entitlements'):
    with (root / name).open('rb') as f:
        assert app_group in plistlib.load(f)['com.apple.security.application-groups']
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
            env.update(TEST_STATUS=status, TEST_PROFILE=profile, TEST_PREFIX=prefix, TEST_SCOPE=scope, TEST_APP_GROUP=app_group)
            subprocess.run([str(binary)], env=env, check=True)
for path in ('Telegram-Mac/Info.plist', 'TelegramShare/Info.plist'):
    with (root / path).open('rb') as f:
        assert plistlib.load(f)['TELEGRAM_RELEASE_PROFILE'] == '$(TELEGRAM_RELEASE_PROFILE)'
print('direct profile selection synthetic checks passed')
