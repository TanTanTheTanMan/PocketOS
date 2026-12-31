import AVFoundation
import CoreLocation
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
    func testWeatherMessage() throws {
        let json = """
        {"utc_offset_seconds":-18000,"current":{"time":1797904800,"temperature_2m":42.3,"apparent_temperature":-0.4,"relative_humidity_2m":26,"wind_speed_10m":6.3,"weather_code":0},
        "hourly":{"time":[1797904800,1797908400],"temperature_2m":[42.3,41.5],"weather_code":[0,3],"precipitation_probability":[0,null]},
        "daily":{"time":[1797829200,1797915600],"temperature_2m_max":[54.6,46.1],"temperature_2m_min":[37.6,31.7],"weather_code":[3,61],"precipitation_probability_max":[6,101]}}
        """
        XCTAssertEqual(WeatherSync.message(Data(json.utf8), place: "S\u{E3}o Paulo \u{1F327}", fahrenheit: true),
                       "W1\nSao Paulo \nF\n1797904800\n42,0,26,6,0\n21,42,0,0|22,42,3,0\nMon,55,38,3,6|Tue,46,32,61,100")
        XCTAssertNil(WeatherSync.message(Data("{}".utf8), place: "A", fahrenheit: true))
        XCTAssertEqual(WeatherSync.url(40.7, -74, true)?.host, "api.open-meteo.com")
    }
    func testSlackPieces() throws {
        XCTAssertEqual(SlackRelay.channel(in: "https://example.slack.com/archives/C0123456789/p1797904800000100"), "C0123456789")
        XCTAssertNil(SlackRelay.channel(in: "https://example.slack.com/archives/D0123456789"), "a dot ignores app messages in a direct message")
        XCTAssertEqual(SlackRelay.escape("<!channel> & co"), "&lt;!channel&gt; &amp; co")
        XCTAssertEqual(SlackRelay.plain(" See <https://example.com|the page> &amp; &lt;b&gt; "), "See the page & <b>")
        XCTAssertEqual(String(decoding: SlackRelay.form(["text": "a+b&c=d e"]), as: UTF8.self), "text=a%2Bb%26c%3Dd%20e")
        let json = """
        {"messages":[{"ts":"30.000200","user":"UDOT","text":"Later"},{"ts":"30.000100","user":"UDOT","text":"Sooner"},
                     {"ts":"20.000000","user":"UME","text":"Mine"},{"ts":"10.000000","user":"UDOT","text":"","reply_count":1},
                     {"ts":"5.000000","user":"UDOT","subtype":"channel_join","text":"joined"},{"ts":"bad","user":"UDOT","text":"x"}]}
        """
        let all = try JSONDecoder().decode(SlackRelay.Messages.self, from: Data(json.utf8)).messages
        XCTAssertEqual(SlackRelay.plain("<@UME> done"), "done")
        let found = SlackRelay.answers(all, me: "UME")
        XCTAssertEqual(found.map(\.text), ["[Open Slack to see this one]", "Sooner", "Later"])
        XCTAssertEqual([UInt8](found[1].payload.prefix(9)), [30, 0, 0, 0, 100, 0, 0, 0, UInt8(ascii: "S")])
        XCTAssertLessThanOrEqual(DotReply(seconds: 1, micros: 1, text: String(repeating: "é", count: 2000)).payload.count, 908)
    }
    func testDotMessageParts() {
        var parts = DotParts()
        XCTAssertNil(parts.add(Data([1, 0x84, 7, 0, 2]) + Data("Dot\nHel".utf8)))
        XCTAssertEqual(parts.add(Data([1, 0x84, 7, 1, 2]) + Data("lo".utf8)), DotMessage(id: 7, name: "Dot", text: "Hello"))
        XCTAssertNil(parts.add(Data([1, 0x84, 7, 1, 2]) + Data("lo".utf8)), "a repeated part")
        XCTAssertNil(parts.add(Data([1, 0x84, 8, 1, 2]) + Data("lo".utf8)), "a missing first part")
        XCTAssertNil(parts.add(Data([1, 0x84, 9, 0, 1]) + Data("Dot\n".utf8)), "no text")
        XCTAssertNil(parts.add(Data([1, 0x84])))
    }
    func testCoverPicksTheRightAlbum() {
        func song(_ t: String, _ a: String, _ c: String) -> CoverArt.Song { CoverArt.Song(trackName: t, artistName: a, collectionName: c, artworkUrl100: c) }
        let songs = [song("Blue", "Someone Else", "Fixture"), song("Blue", "Caf\u{E9} Band", "Greatest Hits"), song("Blue (Live)", "Cafe Band", "Fixture")]
        XCTAssertEqual(CoverArt.best(songs, title: "Blue", artist: "Cafe Band", album: "Fixture")?.artworkUrl100, "Fixture")
        XCTAssertEqual(CoverArt.best(songs, title: "Blue", artist: "Cafe Band", album: "")?.artworkUrl100, "Greatest Hits")
        XCTAssertNil(CoverArt.best(songs, title: "Blue", artist: "Nobody", album: "Fixture"))
        // An album named after its artist must not match every song that features them.
        let guest = [song("Other", "Someone & Cafe Band", "Other (feat. Cafe Band) - Single"), song("Tribute", "Cafe Band", "A Tribute to Cafe Band")]
        XCTAssertNil(CoverArt.best(guest, title: "Blue", artist: "Cafe Band", album: "Cafe Band"))
        XCTAssertEqual(CoverArt.best(guest + [song("", "Cafe Band", "Cafe Band")], title: "Blue", artist: "Cafe Band", album: "Cafe Band")?.artworkUrl100, "Cafe Band")
        XCTAssertNil(CoverArt.best(songs, title: "Blue", artist: "Cafe Band", album: "Not Listed"), "no cover beats a wrong one")
        // The way Spotify writes them.
        XCTAssertEqual(CoverArt.core("Blue (feat. Someone) - Remastered 2011"), "Blue")
        XCTAssertEqual(CoverArt.core("(Untitled)"), "(Untitled)")
        XCTAssertEqual(CoverArt.best(songs, title: "Blue - 2011 Remaster", artist: "Other Singer, Cafe Band", album: "Fixture (Deluxe)")?.artworkUrl100, "Fixture")
    }
    func testCoverPixels() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 640, height: 640), format: format).image { c in
            UIColor.black.setFill(); c.fill(CGRect(x: 0, y: 0, width: 640, height: 320))
            UIColor.white.setFill(); c.fill(CGRect(x: 0, y: 320, width: 640, height: 320))
        }
        let jpeg = try XCTUnwrap(CoverArt.pack(XCTUnwrap(image.cgImage)))
        let b = [UInt8](jpeg)
        // Pocket reads a plain gray JPEG: baseline, 240 x 240, one channel, no extras.
        let frame = try XCTUnwrap(b.indices.dropLast(12).first { b[$0] == 0xFF && b[$0 + 1] == 0xC0 })
        XCTAssertEqual(Array(b[(frame + 4)..<(frame + 12)]), [8, 0, 240, 0, 240, 1, b[frame + 10], 0x11])
        XCTAssertFalse([0xE0, 0xE1, 0xE2].contains(b[3]))
        XCTAssertEqual(UIImage(data: jpeg)?.size, CGSize(width: 240, height: 240))
        let pieces = CoverArt.pieces(Data(count: 2000), id: 9)
        XCTAssertEqual(pieces.map(\.count), [963, 963, 83])
        XCTAssertEqual([UInt8](pieces[2].prefix(3)), [9, 2, 3])
        XCTAssertLessThanOrEqual(pieces[0].count, Channel.maxText)
    }
    func testAgendaMessage() {
        let now = Date(timeIntervalSince1970: 1797904800)
        let items = [AgendaSync.Item(reminder: false, day: 20809, start: 540, end: 570, title: "Caf\u{E9} \u{1F4E6}\nwith Ana"),
                     AgendaSync.Item(reminder: true, day: 0, start: -1, end: -1, title: "\u{1F4E6}")]
        XCTAssertEqual(AgendaSync.message(items, now: now), "C1\n1797904800\nE,20809,540,570,Cafe with Ana\nR,0,-1,Reminder")
        let many = Array(repeating: AgendaSync.Item(reminder: true, day: 20809, start: 600, end: -1, title: String(repeating: "x", count: 90)), count: 40)
        let text = AgendaSync.message(many, now: now)
        XCTAssertLessThanOrEqual(text.utf8.count, Channel.maxText)
        XCTAssertTrue(text.hasSuffix(String(repeating: "x", count: 48)))
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: -5 * 3600)!
        XCTAssertEqual(AgendaSync.day(now, c), 20808)  // 02:00 UTC is still the day before
    }
    func testStreetTile() throws {
        func field(_ id: Int, _ b: [UInt8]) -> [UInt8] { StreetTile.varint(id << 3 | 2) + StreetTile.varint(b.count) + b }
        func text(_ id: Int, _ s: String) -> [UInt8] { field(id, Array(s.utf8)) }
        // A straight road with a needless point in the middle: move to 0,0, then two lines to 4096,0.
        let road = StreetTile.varint(1 << 3 | 1) + [0, 0] + StreetTile.varint(2 << 3 | 2) + [2048, 0, 2048, 0].flatMap { StreetTile.varint($0 * 2) }
        let layer = text(1, "transportation") + text(3, "class") + field(4, text(1, "primary")) + field(2, field(2, [0, 0]) + field(4, road))
        let names = text(1, "transportation_name") + text(3, "name") + field(4, text(1, "Caf\u{E9} Street")) + field(2, field(2, [0, 0]) + field(4, road))
        let small = try XCTUnwrap(StreetTile.convert(Data(field(3, layer) + field(3, names))))
        XCTAssertEqual([UInt8](small), [2, 2, 0, 0, 128, 16, 0] + [10, 128, 4, 0, 128, 8, 11] + Array("Cafe Street".utf8))
        XCTAssertNil(StreetTile.convert(Data([26, 200, 1, 5])))
        for seed in 0..<400 {  // damaged tiles are refused, never a crash
            var b = field(3, layer) + field(3, names)
            b[(seed * 7919) % b.count] = UInt8(truncatingIfNeeded: seed * 31)
            _ = StreetTile.convert(Data(b))
        }
        let packed = try XCTUnwrap(StreetTile.pack(small))
        XCTAssertEqual(Array(packed.prefix(4)), [UInt8(small.count), 0, 0, 0])
        XCTAssertEqual(try (packed.dropFirst(4) as NSData).decompressed(using: .zlib) as Data, small)
    }
    func testMapMessages() {
        let p = Maps.point(CLLocationCoordinate2D(latitude: 0, longitude: 0))
        XCTAssertEqual(p.x, 1 << 23); XCTAssertEqual(p.y, 1 << 23)
        XCTAssertEqual([UInt8](Maps.position((258, 3), heading: 90)), [2, 1, 0, 0, 3, 0, 0, 0, 90, 0])
        XCTAssertEqual(Maps.pieces(Data(count: 2000), id: 7).map(\.count), [963, 963, 83])
        XCTAssertEqual([UInt8](Maps.pieces(Data(), id: 7)[0]), [7, 0, 1])
        let step = 360.0 / Maps.units
        let line = [0.0, 10, 20].map { CLLocationCoordinate2D(latitude: 0, longitude: $0 * step) }
        let m = [UInt8](Maps.message(points: line, steps: [(line[1], "Turn")], metres: 40, seconds: 9, name: "Zo\u{EB}", imperial: true))
        XCTAssertEqual(Array(m.prefix(13)), [1, 40, 9, 3] + Array("Zoe".utf8) + [1, 1, 4] + Array("Tur".utf8))
        XCTAssertEqual(m[14], 3, "the turn in the middle of a straight line stays")
        XCTAssertEqual(Maps.clean("a|b\nc", 9), "a b c")
        XCTAssertEqual(Maps.distance(800, imperial: true), "0.5 mi")
    }
    func testRingerSound() throws {
        XCTAssertEqual(try AVAudioPlayer(data: Ringer.beeps()).duration, 1, accuracy: 0.01)
    }
    func testWebPageBecomesText() throws {
        let base = URL(string: "https://example.com/a/")!
        let w = WebText("""
        <html><head><title>Sample &amp; Co</title><style>p{}</style><script>if (a<b) "</p>"</script></head><body><nav><a href="/menu">Menu</a></nav>
        <!-- <p>hidden</p> --><h1>Big   news</h1><p>The <b>pier</b> <a href='pier?x=1&amp;y=2#top'>opens</a> soon, caf\u{e9} too &#8212; 5 < 6.</p>
        <ul><li>One</li><li><a href="javascript:x()">Two</a></li></ul><a href="http://example.org/z"><div>Card</div><div>More</div></a><p>Again <a href="pier?x=1&y=2">this</a></p></body></html>
        """ + String(repeating: "<p>Long enough to be a real page of text.</p>", count: 8), at: base)
        XCTAssertEqual(w.title, "Sample & Co")
        XCTAssertTrue(w.text.hasPrefix("\u{1}Big news\nThe pier opens [1] soon, cafe too - 5 < 6.\n- One\n- Two\nCard [2]\nMore\nAgain this [1]\nLong"), w.text)
        XCTAssertEqual(w.links.map(\.address), ["https://example.com/a/pier?x=1&y=2", "https://example.org/z"])
        XCTAssertFalse(w.text.contains("Menu"))
        XCTAssertTrue(WebText("<nav><a href='/m'>Menu</a></nav>", at: base).text.contains("Menu [1]"), "a page that is only a menu")
        let m = String(decoding: w.message(base), as: UTF8.self)
        XCTAssertTrue(m.hasPrefix("Sample & Co\nhttps://example.com/a/\n\u{1}Big news") && m.hasSuffix("\u{2}opens\thttps://example.com/a/pier?x=1&y=2\nCard\thttps://example.org/z"))
        for junk in ["<", "<a", "<a href=", "&#xFFFFFFFF;", "<script>", "<!--", "</", "<p title=\"", "&"] { _ = WebText(junk, at: base) }
    }
    func testBrowserAddresses() {
        XCTAssertEqual(Browser.address("example.com/x")?.absoluteString, "https://example.com/x")
        XCTAssertEqual(Browser.address("http://example.com")?.absoluteString, "https://example.com")
        XCTAssertEqual(Browser.address("what is 3.5 miles")?.host, "html.duckduckgo.com")
        XCTAssertEqual(Browser.address("lighthouse")?.query, "q=lighthouse")
        XCTAssertEqual(WebText.link("//duckduckgo.com/l/?uddg=https%3A%2F%2Fexample.com%2Fa&rut=1", URL(string: "https://html.duckduckgo.com/html/")!), "https://example.com/a")
        XCTAssertNil(WebText.link("file:///etc/passwd", URL(string: "https://example.com")!))
    }
    func testMacroKeysMessage() {
        let k = MacroKey(title: "Mute all \u{1F507} and more text", modifiers: 3, key: 7, icon: "Build")
        XCTAssertEqual(k.shortcut, "Ctrl + Shift + D")
        XCTAssertEqual(MacroKey.message([k]), "Mute all and m\t3\t7\tBuild")
        XCTAssertFalse(MacroKey(title: "\u{1F507}").usable)
        XCTAssertEqual(MacroKey.keys.first { $0.name == "F13" }?.code, 104)
        XCTAssertEqual(MacroKey.keys.first { $0.name == "F1" }?.code, 58)
        XCTAssertLessThan(MacroKey.message(Array(repeating: k, count: 20)).utf8.count, Channel.maxText)
    }
    func testUpdateFile() throws {
        let image = Data((0..<2500).map { UInt8($0 & 255) }), manifest = Data(#"{"firmware_version":"3.1","image_size":2500}"#.utf8)
        let head = Data("PUPD1\0\0\0".utf8) + withUnsafeBytes(of: UInt32(manifest.count).littleEndian) { Data($0) }
        let f = try XCTUnwrap(UpdateFile(head + manifest + image))
        XCTAssertEqual(f.version, "3.1")
        XCTAssertEqual(f.part(at: 1980), Data([0xBC, 7, 0, 0]) + image.suffix(520))
        XCTAssertNil(UpdateFile(head + manifest + image.dropLast()))
        XCTAssertNil(UpdateFile(Data("something else entirely".utf8)))
    }
    func testUnbuiltFeaturesSayNo() {
        var s = DeviceState()
        s.live = true
        s.conn = .connected
        XCTAssertEqual(s.blockReason("link", item: "contacts"), "Not available yet")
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
