import os
from pathlib import Path
import plistlib
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3]
here = Path(__file__).resolve().parent
source = root / 'packages/ApiCredentials/Sources/ApiCredentials'
share = (root / 'TelegramShare/ShareViewController.swift').read_text()
lease_start = share.index('private enum ShareProfileLease')
lease_end = share.index('\nclass ShareViewController:', lease_start)
lease = share[lease_start:lease_end].replace('ApiEnvironment.legacyContainerURL', 'URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)')
view_start = share.index('override func viewDidLoad() {', lease_end)
view_end = share.index('        if localWipeMarkerExists', view_start)
view = share[view_start:view_end].replace('ApiEnvironment.containerURL', 'syntheticContainerURL()')
program = '''
import Foundation
import Cocoa
import Darwin
func evaluateApiData() -> String? { nil }
func syntheticContainerURL() -> URL? {
    CommandLine.arguments[2] == "present" ? URL(fileURLWithPath: CommandLine.arguments[1]) : nil
}
final class SyntheticExtensionContext {
    var error: Error?
    func cancelRequest(withError error: Error) { self.error = error }
}
class SyntheticBaseController {
    let extensionContext: SyntheticExtensionContext? = SyntheticExtensionContext()
    func viewDidLoad() {}
}
''' + lease + '''
class ShareViewController: SyntheticBaseController {
''' + view + '''
        _ = containerUrl
        print("continued")
    }
}
let controller = ShareViewController()
controller.viewDidLoad()
if let error = controller.extensionContext?.error {
    print("cancelled:" + error.localizedDescription)
} else {
    print("no-cancel")
}
'''

with tempfile.TemporaryDirectory(prefix='synthetic-share-view-', dir=here) as directory:
    base = Path(directory)
    contents = base / 'ShareProbe.app/Contents'
    binary = contents / 'MacOS/Probe'
    binary.parent.mkdir(parents=True)
    swift = base / 'main.swift'
    swift.write_text(program)
    subprocess.run(['swiftc', str(source / 'Config.swift'), str(source / 'Configuration.swift'), str(source / 'ProfileLifetimeLease.swift'), str(source / 'ProfileLeaseBootstrap.swift'), str(swift), '-o', str(binary)], check=True)
    group = base / 'group'
    group.mkdir(mode=0o700)
    env = os.environ.copy()
    env.pop('TG_ISOLATED_PROFILE', None)

    def run(pinned, container):
        info = {'CFBundleIdentifier': 'org.example.synthetic.share', 'CFBundleExecutable': 'Probe', 'CFBundlePackageType': 'XPC!', 'SOURCE': 'DEBUG'}
        if pinned:
            info['TELEGRAM_BOOTSTRAP_PROFILE'] = 'local-prod'
        (contents / 'Info.plist').write_bytes(plistlib.dumps(info))
        return subprocess.run([str(binary), str(group), container], env=env, text=True, capture_output=True, check=True).stdout.splitlines()

    missing = run(True, 'missing')
    assert len(missing) == 1 and missing[0].startswith('cancelled:Telegram can'), missing
    assert run(False, 'missing') == ['no-cancel']
    assert run(True, 'present') == ['continued', 'no-cancel']

print('share profile-unavailable synthetic checks passed')
