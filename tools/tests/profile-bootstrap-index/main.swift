import Foundation

func evaluateApiData() -> String? { nil }

enum SyntheticGroup {
    static var lookups = 0
    static var url: URL? {
        lookups += 1
        guard let path = ProcessInfo.processInfo.environment["TEST_GROUP"] else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }
}

let environment = ProcessInfo.processInfo.environment
let status: String
switch ApiEnvironment.profileBootstrapStatus {
case .unconfigured: status = "unconfigured"
case let .pinned(profile): status = "pinned:" + profile
case let .environment(profile): status = "environment:" + profile
case .invalid: status = "invalid"
}
let actual = [status, ApiEnvironment.isolatedTestProfile ?? "", ApiEnvironment.prefix, ApiEnvironment.keychainScope ?? "", String(ApiEnvironment.reusesExistingProfile)]
let expected = [environment["TEST_STATUS"] ?? "", environment["TEST_PROFILE"] ?? "", environment["TEST_PREFIX"] ?? "", environment["TEST_SCOPE"] ?? "", environment["TEST_RECOVERY"] ?? "false"]
guard actual == expected else {
    fputs("bootstrap values did not match synthetic fixture\n", stderr)
    exit(1)
}
if status == "invalid" {
    guard ApiEnvironment.containerURL == nil else { exit(2) }
    ApiEnvironment.migrate()
    guard SyntheticGroup.lookups == 0 else { exit(3) }
}
if let expectedRoot = environment["TEST_ROOT"] {
    guard ApiEnvironment.containerURL?.path ?? "" == expectedRoot else { exit(4) }
}
if environment["TEST_MIGRATE"] == "1" {
    ApiEnvironment.migrate()
}
