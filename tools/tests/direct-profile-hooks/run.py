from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3]
source = (root / 'Telegram-Mac/packages-integration/hooks/PasscodeUIHooksInstall.swift').read_text()
start = source.index('func syncPasscodeCredential(code: String, rootPath: String)')
end = source.index('private func databaseEncryption(acceptingPasscode code: String)')
methods = source[start:end]
stubs = '''
import Foundation
var writes = 0
var initializations = 0
enum ApiEnvironment { static var releaseDirectProfile: String? = "synthetic" }
final class AppEncryptionParameters {
    init(path: String) { initializations += 1 }
    func hasPasscode() -> Bool { true }
    func applyPasscode(_ value: String) { writes += 1 }
    func decrypt() -> Int? { 1 }
}
enum PasscodeKind { case digits4 }
enum PasscodeCredentialSyncError: Error { case recoveryRequired }
func passcodeCredentialKind(for code: String) -> PasscodeKind { .digits4 }
let walletPasscodeCredentialManagedKey = "synthetic"
final class PasscodeCredentialStore {
    static let shared = PasscodeCredentialStore()
    func managedReference() throws -> Bool?? { writes += 1; return nil }
    func migrateLegacy(code: String, kind: PasscodeKind) throws -> Int { writes += 1; return 1 }
    func setPasscode(_ code: String, kind: PasscodeKind, session: Int?) throws -> Int { writes += 1; return 1 }
}
'''
assert 'func adoptPasscodeCredential' in methods
main = '''
syncPasscodeCredential(code: "1234", rootPath: "/synthetic")
let encryption = AppEncryptionParameters(path: "/synthetic")
initializations = 0
syncPasscodeCredential(code: "1234", verified: encryption)
do { try adoptPasscodeCredential(code: "1234"); fatalError("direct adoption unexpectedly succeeded") }
catch PasscodeCredentialSyncError.recoveryRequired { }
guard writes == 0, initializations == 0 else { fatalError("direct profile wrote credentials") }
print("direct profile automatic credential guards passed")
'''
with tempfile.TemporaryDirectory(prefix='direct-profile-hooks-') as directory:
    source_path = Path(directory) / 'main.swift'
    executable = Path(directory) / 'test'
    source_path.write_text(stubs + methods + main)
    subprocess.run(['swiftc', str(source_path), '-o', str(executable)], check=True)
    subprocess.run([str(executable)], check=True)
