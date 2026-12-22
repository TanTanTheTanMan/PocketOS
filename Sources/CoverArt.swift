import UIKit

/// Finds an album cover in Apple's public catalog and turns it into 16 grays for Pocket.
/// Only the title, artist and album are sent, to Apple.
enum CoverArt {
    static let size = 320, piece = 960  // must match core/connectivity/media.hpp

    struct Song: Decodable {
        let trackName: String?, artistName: String?, collectionName: String?, artworkUrl100: String?
    }
    private struct Answer: Decodable { let results: [Song] }

    /// Packed pixels, or nil when Apple has no matching cover.
    static func find(_ track: String) async throws -> Data? {
        let t = track.components(separatedBy: "\n")
        guard t.count == 3, let url = search(title: t[0], artist: t[1], album: t[2]) else { return nil }
        let answer = try JSONDecoder().decode(Answer.self, from: await load(url))
        guard let art = best(answer.results, title: t[0], artist: t[1], album: t[2])?.artworkUrl100,
              let picture = URL(string: art.replacingOccurrences(of: "100x100bb", with: "640x640bb")), picture.scheme == "https",
              let image = UIImage(data: try await load(picture))?.cgImage else { return nil }
        return pack(image)
    }

    private static func load(_ url: URL) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    static func search(title: String, artist: String, album: String) -> URL? {
        guard !artist.isEmpty, !(title + album).isEmpty else { return nil }
        var u = URLComponents(string: "https://itunes.apple.com/search")
        u?.queryItems = [URLQueryItem(name: "term", value: "\(title.isEmpty ? album : title) \(artist)"), URLQueryItem(name: "entity", value: "song"),
                         URLQueryItem(name: "limit", value: "25"), URLQueryItem(name: "country", value: Locale.current.region?.identifier ?? "US")]
        return u?.url
    }

    /// The artist has to match; then the right album wins over the right title.
    static func best(_ songs: [Song], title: String, artist: String, album: String) -> Song? {
        func plain(_ s: String?) -> String {
            (s ?? "").folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).filter { $0.isLetter || $0.isNumber }
        }
        func match(_ a: String?, _ b: String) -> Int {
            let x = plain(a), y = plain(b)
            return x.isEmpty || y.isEmpty ? 0 : x == y ? 2 : x.contains(y) || y.contains(x) ? 1 : 0
        }
        var found: (song: Song, score: Int)?
        for s in songs where match(s.artistName, artist) > 0 {
            let score = match(s.collectionName, album) * 3 + match(s.trackName, title)
            if score > found?.score ?? 0 { found = (s, score) }
        }
        return found?.song
    }

    /// Two pixels per byte. Floyd-Steinberg dithering keeps skies and skin smooth in 16 grays.
    static func pack(_ image: CGImage) -> Data? {
        var gray = [UInt8](repeating: 255, count: size * size)
        let drawn = gray.withUnsafeMutableBytes { b -> Bool in
            guard let c = CGContext(data: b.baseAddress, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            c.interpolationQuality = .high
            c.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
            return true
        }
        guard drawn else { return nil }
        var v = gray.map { Int($0) * 16 }
        var out = Data(count: size * size / 2)
        for y in 0..<size {
            for x in 0..<size {
                let i = y * size + x
                let level = min(15, max(0, (v[i] + 136) / 272))
                let error = v[i] - level * 272
                if x + 1 < size { v[i + 1] += error * 7 / 16 }
                if y + 1 < size {
                    if x > 0 { v[i + size - 1] += error * 3 / 16 }
                    v[i + size] += error * 5 / 16
                    if x + 1 < size { v[i + size + 1] += error / 16 }
                }
                out[i / 2] |= UInt8(x % 2 == 0 ? level << 4 : level)
            }
        }
        return out
    }

    static func pieces(_ pixels: Data, id: UInt8) -> [Data] {
        stride(from: 0, to: pixels.count, by: piece).enumerated().map { i, at in Data([id, UInt8(i)]) + pixels[at..<min(at + piece, pixels.count)] }
    }
}
