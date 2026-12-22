import ImageIO
import UIKit

/// Finds an album cover in Apple's public catalog and makes it a small gray JPEG for Pocket.
/// Only the title, artist and album are sent, to Apple.
enum CoverArt {
    static let size = 240, piece = 960, maxPieces = 20  // must match core/connectivity/media.hpp

    struct Song: Decodable {
        let trackName: String?, artistName: String?, collectionName: String?, artworkUrl100: String?
    }
    private struct Answer: Decodable { let results: [Song] }

    /// A JPEG, or nil when Apple has no matching cover.
    static func find(_ track: String) async throws -> Data? {
        let t = track.components(separatedBy: "\n")
        guard t.count == 3, let url = search(title: t[0], artist: t[1], album: t[2]) else { return nil }
        let answer = try JSONDecoder().decode(Answer.self, from: await load(url))
        guard let art = best(answer.results, title: t[0], artist: t[1], album: t[2])?.artworkUrl100,
              let picture = URL(string: art.replacingOccurrences(of: "100x100bb", with: "600x600bb")), picture.scheme == "https",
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

    /// Around 7 KB. Pocket enlarges it and dithers it to its 16 grays.
    static func pack(_ image: CGImage) -> Data? {
        guard let c = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        c.interpolationQuality = .high
        c.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
        guard let small = c.makeImage() else { return nil }
        for quality in [0.6, 0.4, 0.2] {
            let out = NSMutableData()
            guard let d = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(d, small, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            guard CGImageDestinationFinalize(d) else { return nil }
            let jpeg = withoutExtras(out as Data)
            if jpeg.count <= piece * maxPieces { return jpeg }
        }
        return nil
    }

    /// Drops color profiles and other notes (APP and comment segments), which Pocket does not use.
    static func withoutExtras(_ jpeg: Data) -> Data {
        let b = [UInt8](jpeg)
        guard b.count > 4 else { return jpeg }
        var out = Array(b[0..<2])
        var i = 2
        while i + 3 < b.count, b[i] == 0xFF, b[i + 1] != 0xDA {
            let end = min(b.count, i + 2 + (Int(b[i + 2]) << 8) + Int(b[i + 3]))
            if !(0xE0...0xEF).contains(b[i + 1]), b[i + 1] != 0xFE { out += b[i..<end] }
            i = end
        }
        return Data(out + b[i...])
    }

    static func pieces(_ jpeg: Data, id: UInt8) -> [Data] {
        let count = (jpeg.count + piece - 1) / piece
        return (0..<count).map { Data([id, UInt8($0), UInt8(count)]) + jpeg.dropFirst($0 * piece).prefix(piece) }
    }
}
