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
    func testLongTextIsSplitAndCutBetweenCharacters() {
        let data = Channel.utf8(String(repeating: "\u{1F4E6}", count: 400))
        XCTAssertEqual(data.count, 1000)
        let frames = Channel.frames(.note, request: 7, payload: data, limit: 512)
        XCTAssertTrue(frames.allSatisfy { $0.count <= Channel.maxFrame && $0[4] == UInt8(frames.count) })
        XCTAssertEqual(frames.map { $0.dropFirst(5) }.reduce(Data(), +), data)
        XCTAssertEqual(Channel.frames(.hello, request: 1, payload: Data(), limit: 20).count, 1)
        XCTAssertEqual(Channel.utf8("ab\u{1F4E6}", limit: 5), Data("ab".utf8))
    }
    func testStatusParsingRejectsBadFrames() throws {
        var f = Data([1, 0x81, 0, 0, 1, 77, 0b10111, 40, 0, 48, 0, 0, 0, 120, 0, 0, 4]) + Data("home".utf8) + Data([4]) + Data("0.10".utf8)
        let s = try XCTUnwrap(PocketStatus(f))
        XCTAssertEqual([s.battery, s.light, s.sdFreeMB, s.sdTotalMB], [77, 40, 12288, 30720])
        XCTAssertTrue(s.charging && s.locked && s.sd && !s.lightOn && s.control)
        XCTAssertEqual([s.screen, s.firmware], ["home", "0.10"])
        for n in 0..<f.count { XCTAssertNil(PocketStatus(f.prefix(n)), "\(n)") }
        f[16] = 200
        XCTAssertNil(PocketStatus(f))
    }
    func testUnbuiltFeaturesSayNo() {
        var s = DeviceState()
        s.live = true
        s.conn = .connected
        XCTAssertEqual(s.blockReason("link", item: "calendar"), "Not available yet")
        XCTAssertEqual(s.blockReason("link", item: "sendNote"), "")
        s.control = false
        XCTAssertFalse(s.controlBlock.isEmpty)
        s.control = true
        XCTAssertTrue(s.controlBlock.isEmpty)
    }
    func testRealHardwareReportsNothingItCannotKnow() {
        var s = DeviceState()
        s.conn = .unauth
        s.telemetry = false
        XCTAssertEqual(s.value("battery"), "—")
        XCTAssertEqual(s.value("lock"), "Unknown")
    }
}
