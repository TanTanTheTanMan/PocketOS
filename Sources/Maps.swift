import CoreLocation
import MapKit

/// Finds places, routes, streets and your position for the map on Pocket. Runs only while Pocket shows a map or gives
/// directions, and keeps nothing about where you were except street squares in the app's cache.
/// Places and routes come from Apple Maps, streets from openfreemap.org (OpenStreetMap data).
final class Maps: NSObject, CLLocationManagerDelegate {
    static let units = Double(1 << 24)  // Pocket's coordinates: zoom 14 squares of 1024 units
    /// Sends one message; false when Pocket did not take it.
    var send: ((Message, Data) async -> Bool)?

    private let manager = CLLocationManager()
    private var following = false
    private var here: CLLocation?
    private var sentAt = Date.distantPast, sentPlace: CLLocation?
    private var found: [MKMapItem] = []
    private var target: MKMapItem?
    private var source: String?
    private var work: Task<Void, Never>?
    private var routeID: UInt8 = 0
    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.default
        c.urlCache = URLCache(memoryCapacity: 4 << 20, diskCapacity: 300 << 20)  // streets seen before work without internet
        c.requestCachePolicy = .returnCacheDataElseLoad
        c.timeoutIntervalForRequest = 15
        return URLSession(configuration: c)
    }()

    override init() {
        super.init()
        manager.delegate = self
        manager.activityType = .otherNavigation
        manager.pausesLocationUpdatesAutomatically = false
    }

    // MARK: What Pocket asks

    @MainActor func ask(_ text: String) {
        guard let kind = text.first else { return }
        let rest = String(text.dropFirst())
        switch kind {
        case "P": rest == "1" ? follow() : stop()
        case "E": target = nil; work?.cancel(); if !following { stop() }
        case "S": run { await self.search(rest) }
        case "D", "W":
            if rest != "-" { guard let i = Int(rest), found.indices.contains(i) else { return say("Search again") }; target = found[i] }
            run { await self.route(walking: kind == "W", again: rest == "-") }
        case "T":
            let n = rest.split(separator: ",").compactMap { Int($0) }
            guard n.count == 4, (0...255).contains(n[0]), [10, 14].contains(n[1]), (0..<(1 << n[1])).contains(n[2]), (0..<(1 << n[1])).contains(n[3]) else { return }
            background { await self.tile(id: UInt8(n[0]), z: n[1], x: n[2], y: n[3]) }
        default: break
        }
    }

    @MainActor private func run(_ job: @escaping () async -> Void) {
        work?.cancel()
        work = background(job)
    }
    @MainActor @discardableResult private func background(_ job: @escaping () async -> Void) -> Task<Void, Never> {
        let time = UIApplication.shared.beginBackgroundTask()
        return Task { @MainActor in
            await job()
            UIApplication.shared.endBackgroundTask(time)
        }
    }
    @MainActor private func say(_ problem: String) { background { _ = await self.send?(.mapPlaces, Channel.utf8("!" + problem)) } }

    // MARK: Position

    /// iOS shows its questions only while the app is open, so an earlier request from Pocket is repeated here.
    @MainActor func opened() {
        guard UserDefaults.standard.bool(forKey: "map.used") else { return }
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse: manager.requestAlwaysAuthorization()
        default: break
        }
    }
    @MainActor private func follow() {
        following = true
        UserDefaults.standard.set(true, forKey: "map.used")
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization(); say("Allow location in PocketLink on your iPhone")
        case .authorizedAlways, .authorizedWhenInUse: begin()
        default: say("Location is off for PocketLink in iPhone Settings")
        }
    }
    @MainActor private func begin() {
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = 5
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        manager.startUpdatingLocation()
        sentAt = .distantPast
        if let l = manager.location, l.timestamp.timeIntervalSinceNow > -300 { here = l; tellPosition() }
        // Pocket wakes the app in your pocket. iOS only allows that to start location with "Always".
        if manager.authorizationStatus == .authorizedWhenInUse {
            if UIApplication.shared.applicationState == .active { manager.requestAlwaysAuthorization() }
            else { say("Open PocketLink once, or set its location to Always") }
        }
    }
    @MainActor func stop() {
        following = false
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        here = nil
        sentPlace = nil
    }
    /// Pocket is out of reach or restarted: it asks again when it needs a map.
    @MainActor func disconnected() { if target == nil { stop() } }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        DispatchQueue.main.async { if self.following, [.authorizedAlways, .authorizedWhenInUse].contains(manager.authorizationStatus) { self.begin() } }
    }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let l = locations.last, l.horizontalAccuracy >= 0, l.horizontalAccuracy < 200 else { return }
        DispatchQueue.main.async { self.here = l; self.tellPosition() }
    }
    @MainActor private func tellPosition() {
        guard following, let l = here, Date().timeIntervalSince(sentAt) >= 2 else { return }
        sentAt = Date()
        sentPlace = l
        let p = Self.point(l.coordinate), heading = l.course >= 0 && l.speed > 0.7 ? UInt16(Int(l.course) % 360) : UInt16.max
        background { _ = await self.send?(.mapPosition, Self.position(p, heading: heading)) }
    }

    // MARK: Places and routes

    @MainActor private func whereAmI() async -> CLLocation? {
        for _ in 0..<20 {
            if let here { return here }
            try? await Task.sleep(for: .milliseconds(500))
            if Task.isCancelled { return nil }
        }
        return nil
    }

    @MainActor private func search(_ text: String) async {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = text
        let here = await whereAmI()
        if let here { request.region = MKCoordinateRegion(center: here.coordinate, latitudinalMeters: 30000, longitudinalMeters: 30000) }
        do {
            let items = try await MKLocalSearch(request: request).start().mapItems
            guard !Task.isCancelled else { return }
            found = Array(items.prefix(5))
        } catch {
            guard !Task.isCancelled else { return }
            return say((error as? MKError)?.code == .placemarkNotFound ? "Nothing found" : "Couldn't search. Check the internet connection.")
        }
        let imperial = Locale.current.measurementSystem != .metric
        let lines = found.map { item -> String in
            let away = here.flatMap { h in item.placemark.location.map { Self.distance($0.distance(from: h), imperial: imperial) } }
            let street = [item.placemark.subThoroughfare, item.placemark.thoroughfare].compactMap { $0 }.joined(separator: " ")
            let detail = [street.isEmpty ? nil : street, item.placemark.locality, away].compactMap { $0 }.joined(separator: ", ")
            return Self.clean(item.name ?? "Place", 50) + "|" + Self.clean(detail, 70)
        }
        _ = await send?(.mapPlaces, Channel.utf8(lines.isEmpty ? "!Nothing found" : lines.joined(separator: "\n")))
    }

    @MainActor private func route(walking: Bool, again: Bool) async {
        guard let target else { return }
        guard let from = await whereAmI() else { return Task.isCancelled ? () : say("Your iPhone doesn't know where it is yet") }
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: from.coordinate))
        request.destination = target
        request.transportType = walking ? .walking : .automobile
        guard let route = try? await MKDirections(request: request).calculate().routes.first, !Task.isCancelled else {
            return Task.isCancelled || again ? () : say("No way there was found")
        }
        let steps = route.steps.compactMap { s -> (CLLocationCoordinate2D, String)? in
            guard s.polyline.pointCount > 0, !s.instructions.isEmpty else { return nil }
            return (s.polyline.points()[0].coordinate, s.instructions)
        }
        let points = (0..<route.polyline.pointCount).map { route.polyline.points()[$0].coordinate }
        let data = Self.message(points: points, steps: steps, metres: route.distance, seconds: route.expectedTravelTime,
                                name: target.name ?? "your destination", imperial: Locale.current.measurementSystem != .metric)
        routeID &+= 1
        for piece in Self.pieces(data, id: routeID) { guard await send?(.mapRoute, piece) == true else { return } }
    }

    // MARK: Streets

    @MainActor private func tile(id: UInt8, z: Int, x: Int, y: Int) async {
        guard let small = await streets(z: z, x: x, y: y) else { return }  // no internet: Pocket asks again
        for piece in Self.pieces(small, id: id) { guard await send?(.mapTile, piece) == true else { return } }
    }

    private func streets(z: Int, x: Int, y: Int) async -> Data? {
        if source == nil { source = UserDefaults.standard.string(forKey: "map.source") }
        for attempt in 0..<2 {
            if source == nil || attempt == 1 {  // the address changes with every new edition of the map
                guard let url = URL(string: "https://tiles.openfreemap.org/planet") else { return nil }
                var fresh = URLRequest(url: url)
                fresh.cachePolicy = .reloadIgnoringLocalCacheData
                struct Index: Decodable { let tiles: [String] }
                guard let (data, _) = try? await session.data(for: fresh), let first = (try? JSONDecoder().decode(Index.self, from: data))?.tiles.first,
                      first.hasPrefix("https://tiles.openfreemap.org/") else { return nil }
                source = first
                UserDefaults.standard.set(first, forKey: "map.source")
            }
            guard let url = URL(string: source!.replacingOccurrences(of: "{z}", with: "\(z)").replacingOccurrences(of: "{x}", with: "\(x)").replacingOccurrences(of: "{y}", with: "\(y)")),
                  let (data, response) = try? await session.data(from: url), let status = (response as? HTTPURLResponse)?.statusCode else { return nil }
            if status == 204 || (status == 200 && data.isEmpty) { return Data() }
            if status == 200 { return StreetTile.convert(data).map { StreetTile.pack($0) ?? Data() } }
        }
        return Data()
    }

    // MARK: Pieces that can be tested

    static func point(_ c: CLLocationCoordinate2D) -> (x: Int, y: Int) {
        let lat = min(85, max(-85, c.latitude)) * .pi / 180
        return (Int((c.longitude + 180) / 360 * units), Int((1 - asinh(tan(lat)) / .pi) / 2 * units))
    }

    static func position(_ p: (x: Int, y: Int), heading: UInt16) -> Data {
        var d = Data()
        for v in [UInt32(clamping: p.x), UInt32(clamping: p.y)] { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        withUnsafeBytes(of: heading.littleEndian) { d.append(contentsOf: $0) }
        return d
    }

    static func pieces(_ data: Data, id: UInt8) -> [Data] {
        let size = 960, count = max(1, (data.count + size - 1) / size)
        guard count <= 255 else { return [] }
        return (0..<count).map { Data([id, UInt8($0), UInt8(count)]) + data.dropFirst($0 * size).prefix(size) }
    }

    /// Same layout as parse_route in core/maps/street_map.cpp.
    static func message(points: [CLLocationCoordinate2D], steps: [(at: CLLocationCoordinate2D, text: String)],
                        metres: Double, seconds: Double, name: String, imperial: Bool) -> Data {
        let all = points.map { c -> StreetTile.P in let p = point(c); return StreetTile.P(Double(p.x), Double(p.y)) }
        // Turns stay exact; between them the line may lose points that make no visible difference.
        var turns: [(Int, String)] = []
        var from = 0
        for s in steps {
            let p = point(s.at), q = StreetTile.P(Double(p.x), Double(p.y))
            guard let i = (from..<all.count).min(by: { StreetTile.distance(all[$0], q) < StreetTile.distance(all[$1], q) }) else { break }
            turns.append((i, s.text))
            from = i
        }
        var tolerance = 1.5, line: [StreetTile.P] = [], at: [Int] = []
        repeat {
            line = Array(all.prefix(1)); at = []
            var last = 0
            for i in turns.map(\.0) + [all.count - 1] {
                if i > last { line += StreetTile.simplify(all[last...i], tolerance).dropFirst(); last = i }
                at.append(line.count - 1)
            }
            tolerance *= 2
        } while line.count > 12000
        if line.count == 1 { line.append(line[0]) }
        func text(_ s: String, _ n: Int) -> [UInt8] { let a = StreetTile.ascii(s, limit: n); return StreetTile.varint(a.count) + a }
        var d = StreetTile.varint(imperial ? 1 : 0) + StreetTile.varint(Int(metres)) + StreetTile.varint(Int(seconds)) + text(name, 60)
        let kept = Array(zip(at, turns.map(\.1)).prefix(500))
        d += StreetTile.varint(kept.count)
        for (i, t) in kept { d += StreetTile.varint(i) + text(t, 100) }
        return Data(d + StreetTile.steps(line))
    }

    static func clean(_ s: String, _ n: Int) -> String {
        String(s.replacingOccurrences(of: "|", with: " ").components(separatedBy: .newlines).joined(separator: " ").prefix(n))
    }
    static func distance(_ m: Double, imperial: Bool) -> String {
        let v = imperial ? m / 1609.344 : m / 1000
        return String(format: v < 10 ? "%.1f " : "%.0f ", v) + (imperial ? "mi" : "km")
    }
}
