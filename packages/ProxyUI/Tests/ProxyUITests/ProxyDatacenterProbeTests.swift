import XCTest
@testable import ProxyUI

final class ProxyDatacenterProbeTests: XCTestCase {
    func testDirectProbeIsNeverAllowedWithoutConfirmedTransport() {
        XCTAssertFalse(canProbeDatacenters(route: .direct, configuredHost: nil, configuredPort: nil, credentialsMatch: true))
        XCTAssertFalse(canProbeDatacenters(route: .direct, configuredHost: "proxy", configuredPort: 443, credentialsMatch: true))
    }

    func testProxyProbeRequiresMatchingEffectiveRoute() {
        let route = ProxyDatacenterProbeRoute.proxy(host: "proxy", port: 443)
        XCTAssertTrue(canProbeDatacenters(route: route, configuredHost: "proxy", configuredPort: 443, credentialsMatch: true))
        XCTAssertFalse(canProbeDatacenters(route: route, configuredHost: "proxy", configuredPort: 443, credentialsMatch: false))
        XCTAssertFalse(canProbeDatacenters(route: route, configuredHost: nil, configuredPort: nil, credentialsMatch: true))
        XCTAssertFalse(canProbeDatacenters(route: route, configuredHost: "other", configuredPort: 443, credentialsMatch: true))
        XCTAssertFalse(canProbeDatacenters(route: route, configuredHost: "proxy", configuredPort: 444, credentialsMatch: true))
        XCTAssertFalse(canProbeDatacenters(route: .unsupported, configuredHost: "proxy", configuredPort: 443, credentialsMatch: true))
    }
}
