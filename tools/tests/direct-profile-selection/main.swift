import Foundation

func evaluateApiData() -> String? { nil }

let environment = ProcessInfo.processInfo.environment
let status: String
switch ApiEnvironment.profileBootstrapStatus {
case .unconfigured: status = "unconfigured"
case let .pinned(profile): status = "pinned:" + profile
case let .environment(profile): status = "environment:" + profile
case .invalid: status = "invalid"
}
let actual = [status, ApiEnvironment.releaseDirectProfile ?? "", ApiEnvironment.prefix, ApiEnvironment.keychainScope ?? ""]
let expected = [environment["TEST_STATUS"] ?? "", environment["TEST_PROFILE"] ?? "", environment["TEST_PREFIX"] ?? "", environment["TEST_SCOPE"] ?? ""]
guard actual == expected else { fputs("direct profile mismatch\n", stderr); exit(1) }
guard ApiEnvironment.group == environment["TEST_APP_GROUP"] else { fputs("application group mismatch\n", stderr); exit(1) }
