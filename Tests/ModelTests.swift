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
    func testPlayMapIsComplete() {
        let map = PlayMap.shared
        for (name, spots) in map.screens {
            XCTAssertNotNil(Bundle.main.path(forResource: "screen-\(name)", ofType: "png"), name)
            if name != "lock" { for s in spots { XCTAssertNotNil(map.screens[s.to], "\(name) -> \(s.to)") } }
        }
    }
    func testRemoteNeverOpensPrivateScreensOrUnlocks() {
        var play = PlayState(remote: true)
        for name in PlayMap.shared.private { XCTAssertNotNil(play.tap(name)); XCTAssertEqual(play.screen, "home") }
        XCTAssertNil(play.tap("calculator"))
        play.lock()
        for key in ["1", "2", "3", "4", "5", "6", "unlock"] { XCTAssertNotNil(play.tap(key)) }
        XCTAssertNotNil(play.home())
        XCTAssertEqual(play.screen, "lock")
    }
    func testDemoLockNeedsSixDigits() {
        var play = PlayState()
        play.lock()
        for _ in 0..<5 { _ = play.tap("1") }
        _ = play.tap("unlock")
        XCTAssertEqual(play.screen, "lock")
        _ = play.tap("1")
        _ = play.tap("unlock")
        XCTAssertEqual(play.screen, "home")
    }
    func testWorkAppsAreLinkedFromNotifications() throws {
        let catalog = Shared.catalog()
        let page = try XCTUnwrap(catalog.integrations.first { $0.id == "notifications" })
        let links = page.sections.flatMap(\.rows).compactMap(\.to)
        XCTAssertEqual(links, catalog.apps.map { "app:\($0.id)" })
    }
    func testRealHardwareReportsNothingItCannotKnow() {
        var s = DeviceState()
        s.conn = .unauth
        s.telemetry = false
        XCTAssertEqual(s.value("battery"), "—")
        XCTAssertEqual(s.value("lock"), "Unknown")
    }
}
