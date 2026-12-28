import os
import fcntl
from pathlib import Path
import plistlib
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3]
here = Path(__file__).resolve().parent
source = root / 'packages/ApiCredentials/Sources/ApiCredentials'
main_text = (root / 'Telegram-Mac/app/main.swift').read_text()
share_text = (root / 'TelegramShare/ShareViewController.swift').read_text()
main_start = main_text.index('private let profileLeaseSession =')
main_end = main_text.index('\nif let profile = ApiEnvironment.releaseDirectProfile', main_start)
main_logic = main_text[main_start:main_end]
refuse_start = main_logic.index('private func refuseProfileBootstrap(')
refuse_end = main_logic.index('\nswitch profileLeaseOutcome', refuse_start)
main_logic = main_logic[:refuse_start] + 'private func refuseProfileBootstrap(_ reason: String) -> Never { print("refused"); exit(71) }\n' + main_logic[refuse_end:]
share_start = share_text.index('private enum ShareProfileLease')
share_end = share_text.index('\nclass ShareViewController:', share_start)
share_logic = share_text[share_start:share_end]
group = 'URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)'
main_logic = main_logic.replace('ApiEnvironment.legacyContainerURL', group)
share_logic = share_logic.replace('ApiEnvironment.legacyContainerURL', group)

assert main_start < main_text.index('UserDefaults.standard.register')
assert main_start < main_text.index('armCrashMarker(')
assert 'withExtendedLifetime(profileLeaseSession)' in main_text
share_guard = share_text.index('ShareProfileLease.begin()', share_end)
assert share_guard < share_text.index('ApiEnvironment.containerURL', share_guard)
assert share_guard < share_text.index('Logger(rootPath:', share_guard)

common = 'import Foundation\nimport Cocoa\nimport Darwin\nfunc evaluateApiData() -> String? { nil }\n'
describe = '''
func describe(_ outcome: ProfileLeaseBootstrap.Outcome) -> String {
    switch outcome {
    case .ready: return "ready"
    case .notRequired: return "not-required"
    case .refused: return "refused"
    }
}
'''
main_program = common + main_logic + describe + '''
setbuf(stdout, nil)
print("\\(describe(profileLeaseOutcome)):\\(ProcessInfo.processInfo.environment["TG_ISOLATED_PROFILE"] ?? "")")
if CommandLine.arguments.count > 2, CommandLine.arguments[2] == "hold" {
    withExtendedLifetime(profileLeaseSession) { _ = readLine() }
}
'''
share_program = common + share_logic + describe + '''
let outcome = ShareProfileLease.begin()
print("\\(describe(outcome)):\\(ProcessInfo.processInfo.environment["TG_ISOLATED_PROFILE"] ?? "")")
if case .ready = outcome { print(describe(ShareProfileLease.begin())) }
'''

with tempfile.TemporaryDirectory(prefix='synthetic-integration-', dir=here) as directory:
    base = Path(directory)
    apps = {}
    for role, code in [('main', main_program), ('share', share_program)]:
        contents = base / (role + '.app') / 'Contents'
        binary = contents / 'MacOS' / 'Probe'
        binary.parent.mkdir(parents=True)
        swift = base / role / 'main.swift'
        swift.parent.mkdir()
        swift.write_text(code)
        subprocess.run(['swiftc', str(source / 'Config.swift'), str(source / 'Configuration.swift'), str(source / 'ProfileLifetimeLease.swift'), str(source / 'ProfileLeaseBootstrap.swift'), str(swift), '-o', str(binary)], check=True)
        apps[role] = (contents, binary)

    def run(role, source_name, pinned=None, environment=None, recovery=None):
        contents, binary = apps[role]
        info = {'CFBundleIdentifier': 'org.example.synthetic.bootstrap', 'CFBundleExecutable': 'Probe', 'CFBundlePackageType': 'APPL' if role == 'main' else 'XPC!', 'SOURCE': source_name}
        if pinned is not None:
            info['TELEGRAM_BOOTSTRAP_PROFILE'] = pinned
        if recovery:
            info.update(TELEGRAM_RECOVERY_PROFILE='local-prod', TELEGRAM_RECOVERY_NAMESPACE='0123456789abcdef0123456789abcdef')
        (contents / 'Info.plist').write_bytes(plistlib.dumps(info))
        env = os.environ.copy()
        env.pop('TG_ISOLATED_PROFILE', None)
        if environment is not None:
            env['TG_ISOLATED_PROFILE'] = environment
        group_path = base / (role + '-' + str(len(list(base.iterdir()))) + '-group')
        group_path.mkdir(mode=0o700)
        result = subprocess.run([str(binary), str(group_path)], env=env, capture_output=True, text=True)
        return result, group_path

    for role in ('main', 'share'):
        result, group_path = run(role, 'DEBUG', pinned='local-prod')
        assert result.returncode == 0, (role, result.stderr)
        assert result.stdout.splitlines()[0] == 'ready:local-prod', (role, result.stdout)
        assert (group_path / '.profile-lifetime-debug-local-prod.lock').is_file()
        if role == 'share': assert result.stdout.splitlines()[1] == 'ready'
        result, group_path = run(role, 'DEBUG', environment='local-prod')
        assert result.returncode == 0 and result.stdout.splitlines()[0] == 'ready:local-prod', (role, result.stderr, result.stdout)
        assert (group_path / '.profile-lifetime-debug-local-prod.lock').is_file()
        result, group_path = run(role, 'DEBUG')
        assert result.returncode == 0 and result.stdout.splitlines()[0] == 'not-required:', (role, result.stderr, result.stdout)
        assert not list(group_path.iterdir())
        result, group_path = run(role, 'DEBUG', pinned='local-prod', environment='other')
        assert result.returncode == (71 if role == 'main' else 0), (role, result.stderr, result.stdout)
        assert result.stdout.splitlines()[0].startswith('refused'), (role, result.stdout)
        assert not list(group_path.iterdir())
        result, group_path = run(role, 'DEBUG', pinned=7)
        assert result.returncode == (71 if role == 'main' else 0), (role, result.stderr, result.stdout)
        assert result.stdout.splitlines()[0].startswith('refused'), (role, result.stdout)
        assert not list(group_path.iterdir())
        result, group_path = run(role, 'STABLE', recovery=True)
        assert result.returncode == (71 if role == 'main' else 0), (role, result.stderr, result.stdout)
        assert result.stdout.splitlines()[0].startswith('refused'), (role, result.stdout)
        assert not list(group_path.iterdir())

    group_path = base / 'shared-group'
    group_path.mkdir(mode=0o700)
    for role in ('main', 'share'):
        contents, _ = apps[role]
        info = {'CFBundleIdentifier': 'org.example.synthetic.bootstrap', 'CFBundleExecutable': 'Probe', 'CFBundlePackageType': 'APPL' if role == 'main' else 'XPC!', 'SOURCE': 'DEBUG', 'TELEGRAM_BOOTSTRAP_PROFILE': 'local-prod'}
        (contents / 'Info.plist').write_bytes(plistlib.dumps(info))
    env = os.environ.copy()
    env.pop('TG_ISOLATED_PROFILE', None)
    main = subprocess.Popen([str(apps['main'][1]), str(group_path), 'hold'], env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, bufsize=1)
    assert main.stdout.readline().strip() == 'ready:local-prod'
    share = subprocess.run([str(apps['share'][1]), str(group_path)], env=env, capture_output=True, text=True, check=True)
    assert share.stdout.splitlines() == ['ready:local-prod', 'ready']
    lock = os.open(group_path / '.profile-lifetime-debug-local-prod.lock', os.O_RDWR)
    try:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            pass
        else:
            raise AssertionError('exclusive migration lock acquired while main holds profile')
    finally:
        os.close(lock)
        main.stdin.write('\n')
        main.stdin.flush()
        assert main.wait(timeout=5) == 0

print('main and share synthetic bootstrap integration passed')
