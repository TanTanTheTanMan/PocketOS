import Foundation

/// Turns an OpenStreetMap vector tile into Pocket's small street format. Same rules as host/map_tiles.py.
enum StreetTile {
    static let size = 1024
    typealias P = SIMD2<Double>

    enum Kind: UInt8, CaseIterable {  // drawing order is `order`
        case motorway = 1, major, middle, minor, path, rail, river, water, park, streetName, place
        static let order: [Kind] = [.park, .water, .river, .path, .minor, .middle, .major, .rail, .motorway, .place, .streetName]
    }
    private static let roads: [String: Kind] = ["motorway": .motorway, "trunk": .motorway, "primary": .major, "secondary": .middle, "tertiary": .middle,
                                                "minor": .minor, "path": .path, "track": .path, "rail": .rail]
    private static let places: Set<String> = ["city", "town", "village", "suburb", "neighbourhood", "hamlet", "quarter"]
    private static let layers: Set<String> = ["transportation", "transportation_name", "water", "waterway", "park", "landcover", "place"]
    private static let greens: Set<String> = ["park", "forest", "wood", "golf_course", "cemetery"]

    // MARK: Reading protocol buffers

    private struct Damaged: Error {}
    private struct Reader {
        let d: ArraySlice<UInt8>
        var at: Int
        init(_ d: ArraySlice<UInt8>) { self.d = d; at = d.startIndex }
        var more: Bool { at < d.endIndex }
        mutating func number() throws -> UInt64 {
            var v: UInt64 = 0, shift: UInt64 = 0
            while at < d.endIndex, shift < 64 {
                let b = d[at]
                at += 1
                v |= UInt64(b & 127) << shift
                if b < 128 { return v }
                shift += 7
            }
            throw Damaged()
        }
        enum Field { case number(UInt64), bytes(ArraySlice<UInt8>), other }
        mutating func field() throws -> (Int, Field) {
            let tag = try number(), id = Int(truncatingIfNeeded: tag >> 3)
            switch tag & 7 {
            case 0: return (id, .number(try number()))
            case 2:
                let n = try number()
                guard n <= UInt64(d.endIndex - at) else { throw Damaged() }
                at += Int(n)
                return (id, .bytes(d[(at - Int(n))..<at]))
            case 1, 5:
                at += tag & 7 == 1 ? 8 : 4
                guard at <= d.endIndex else { throw Damaged() }
                return (id, .other)
            default: throw Damaged()
            }
        }
        mutating func all() throws -> [Int] {
            var out: [Int] = []
            while more { out.append(Int(truncatingIfNeeded: try number())) }
            return out
        }
    }

    private static func geometry(_ c: [Int], extent: Double) throws -> [[P]] {
        var i = 0, x = 0, y = 0
        var lines: [[P]] = []
        while i < c.count {
            let op = c[i] & 7, n = c[i] >> 3
            i += 1
            if op == 7 {
                if let first = lines.last?.first { lines[lines.count - 1].append(first) }
                continue
            }
            guard n >= 0, n <= (c.count - i) / 2 else { throw Damaged() }
            for _ in 0..<n {
                x &+= (c[i] >> 1) ^ -(c[i] & 1)
                y &+= (c[i + 1] >> 1) ^ -(c[i + 1] & 1)
                i += 2
                if op == 1 { lines.append([]) }
                guard !lines.isEmpty, abs(x) < 1 << 24, abs(y) < 1 << 24 else { throw Damaged() }
                lines[lines.count - 1].append(P((Double(x) * Double(size) / extent).rounded(), (Double(y) * Double(size) / extent).rounded()))
            }
        }
        return lines
    }

    // MARK: Writing

    static func varint(_ v: Int) -> [UInt8] {
        var n = UInt64(max(0, v)), out: [UInt8] = []
        while n > 127 { out.append(UInt8(n & 127) | 128); n >>= 7 }
        return out + [UInt8(n)]
    }
    static func zigzag(_ v: Int) -> Int { v >= 0 ? v * 2 : -v * 2 - 1 }

    static func steps(_ p: [P]) -> [UInt8] {
        var out = varint(p.count), x = 0, y = 0
        for q in p {
            out += varint(zigzag(Int(q.x) - x)) + varint(zigzag(Int(q.y) - y))
            x = Int(q.x); y = Int(q.y)
        }
        return out
    }

    static func distance(_ a: P, _ b: P) -> Double { ((a - b) * (a - b)).sum().squareRoot() }

    static func simplify(_ p: ArraySlice<P>, _ tolerance: Double) -> [P] {
        guard p.count > 2, let a = p.first, let b = p.last else { return Array(p) }
        let d = b - a, length = distance(a, b)
        var far = 0.0, at = p.startIndex
        for i in (p.startIndex + 1)..<(p.endIndex - 1) {
            let off = length > 0 ? abs((p[i].x - a.x) * d.y - (p[i].y - a.y) * d.x) / length : distance(p[i], a)
            if off > far { far = off; at = i }
        }
        if far <= tolerance { return [a, b] }
        return simplify(p[p.startIndex...at], tolerance).dropLast() + simplify(p[at...], tolerance)
    }

    /// Pocket's fonts are ASCII.
    static func ascii(_ s: String, limit: Int) -> [UInt8] {
        let plain = s.applyingTransform(.toLatin, reverse: false)?.applyingTransform(.stripDiacritics, reverse: false) ?? s
        let kept = String(plain.unicodeScalars.filter { (32...126).contains($0.value) }.map(Character.init))
        return Array(kept.split(separator: " ").joined(separator: " ").utf8.prefix(limit))
    }

    static func convert(_ tile: Data) -> Data? { try? Data(shapes(tile)) }

    private static func shapes(_ tile: Data) throws -> [UInt8] {
        var items: [Kind: [UInt8]] = [:]
        var names: [[UInt8]: (length: Double, at: P)] = [:]
        func put(_ k: Kind, _ body: [UInt8]) { items[k, default: []] += [k.rawValue] + body }
        func inside(_ p: P) -> Bool { p.x >= 0 && p.y >= 0 && p.x < Double(size) && p.y < Double(size) }
        func label(_ k: Kind, _ p: P, _ weight: Int, _ text: [UInt8]) { put(k, varint(Int(p.x)) + varint(Int(p.y)) + varint(weight) + varint(text.count) + text) }

        var file = Reader([UInt8](tile)[...])
        while file.more {
            guard case (3, .bytes(let layer)) = try file.field() else { continue }
            var name = "", extent = 4096.0, keys: [String] = [], values: [String?] = [], features: [ArraySlice<UInt8>] = []
            var r = Reader(layer)
            while r.more {
                switch try r.field() {
                case (1, .bytes(let b)): name = String(decoding: b, as: UTF8.self)
                case (2, .bytes(let b)): features.append(b)
                case (3, .bytes(let b)): keys.append(String(decoding: b, as: UTF8.self))
                case (4, .bytes(let b)):
                    var v = Reader(b), text: String?
                    while v.more { if case (1, .bytes(let s)) = try v.field() { text = String(decoding: s, as: UTF8.self) } }
                    values.append(text)
                case (5, .number(let n)): extent = Double(max(1, n))
                default: break
                }
            }
            guard layers.contains(name) else { continue }
            for f in features {
                var tags: [String: String] = [:], shape: [Int] = []
                var r = Reader(f)
                while r.more {
                    switch try r.field() {
                    case (2, .bytes(let b)):
                        var v = Reader(b)
                        let t = try v.all()
                        for i in stride(from: 0, to: t.count - 1, by: 2) where keys.indices.contains(t[i]) && values.indices.contains(t[i + 1]) {
                            if let text = values[t[i + 1]] { tags[keys[t[i]]] = text }
                        }
                    case (4, .bytes(let b)): var v = Reader(b); shape = try v.all()
                    default: break
                    }
                }
                let kind = tags["class"] ?? "", text = ascii(tags["name:latin"] ?? tags["name"] ?? tags["ref"] ?? "", limit: 40)
                let lines = try geometry(shape, extent: extent)
                switch name {
                case "transportation":
                    guard let road = roads[kind], !(road == .rail && tags["brunnel"] == "tunnel") else { continue }
                    for l in lines {
                        let p = simplify(l[...], 1)
                        if p.count > 2 || (p.count == 2 && p[0] != p[1]) { put(road, steps(p)) }
                    }
                case "waterway" where ["river", "canal", "stream"].contains(kind):
                    for l in lines where l.count > 1 { put(.river, steps(simplify(l[...], 1.5))) }
                case "water", "park", "landcover":
                    if name == "landcover", !(["wood", "grass"].contains(kind) && greens.contains(tags["subclass"] ?? "")) { continue }
                    let rings = lines.map { simplify($0[...], 1.5) }.filter { $0.count > 3 }
                    if !rings.isEmpty { put(name == "water" ? .water : .park, varint(rings.count) + rings.flatMap(steps)) }
                case "transportation_name" where !text.isEmpty:
                    for l in lines {
                        let length = zip(l, l.dropFirst()).reduce(0) { $0 + distance($1.0, $1.1) }
                        var walked = 0.0
                        for (a, b) in zip(l, l.dropFirst()) {
                            let step = distance(a, b)
                            if step > 0, walked + step >= length / 2 {
                                let q = a + (b - a) * ((length / 2 - walked) / step), p = P(q.x.rounded(), q.y.rounded())
                                if inside(p), length > names[text]?.length ?? 40 { names[text] = (length, p) }
                                break
                            }
                            walked += step
                        }
                    }
                case "place" where !text.isEmpty && places.contains(kind):
                    if let p = lines.first?.first, inside(p) { label(.place, p, ["city": 5000, "town": 4000][kind] ?? 2000, text) }
                default: break
                }
            }
        }
        for (text, n) in names.sorted(by: { $0.value.length > $1.value.length }).prefix(60) { label(.streetName, n.at, Int(n.length.rounded()), text) }
        return Kind.order.flatMap { items[$0] ?? [] }
    }

    /// The plain size, then deflate: what Pocket unpacks.
    static func pack(_ data: Data) -> Data? {
        guard !data.isEmpty, let z = try? (data as NSData).compressed(using: .zlib) else { return nil }
        return withUnsafeBytes(of: UInt32(data.count).littleEndian) { Data($0) } + (z as Data)
    }
}
