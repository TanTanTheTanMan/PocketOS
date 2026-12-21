import XCTest
@testable import PocketLink

final class ModelTests: XCTestCase {
    private let mock = MockDevice()

    func testEveryScenarioDecodes() {
        XCTAssertFalse(mock.scenarios.isEmpty)
        for s in mock.scenarios { XCTAssertEqual(mock.state([s.id]).name, "Pocket", s.id) }
    }
    func testBondingIsNotAuthorization() {
        let s = mock.state(["unauth"])
        XCTAssertFalse(s.linked)
        XCTAssertEqual(s.blockReason("link"), "Pocket is not authorized")
    }
    func testLockBlocksActions() {
        XCTAssertEqual(mock.state(["connected", "locked"]).blockReason("link"), "Unlock Pocket first")
    }
    func testOnlyALiveLinkIsAuthorized() {
        for id in ["disconnected", "reconnecting", "connecting", "unpaired"] {
            XCTAssertNotEqual(mock.state([id]).value("auth"), "Authorized", id)
        }
    }
    func testMissingPermissionShows() throws {
        let page = try XCTUnwrap(Shared.catalog().integrations.first { $0.id == "notifications" })
        XCTAssertEqual(mock.state(["connected", "noPerms"]).integrationStatus(page, on: true).text, "Permission needed")
    }
    func testRealHardwareReportsNothingItCannotKnow() {
        var s = DeviceState()
        s.conn = .unauth
        s.telemetry = false
        XCTAssertEqual(s.value("battery"), "—")
        XCTAssertEqual(s.value("lock"), "Unknown")
    }
}
