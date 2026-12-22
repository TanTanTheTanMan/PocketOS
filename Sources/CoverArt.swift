import ImageIO
import MediaPlayer
import UIKit

/// The album cover of the song that is playing, as a small gray JPEG for Pocket. The Music app hands over its own
/// artwork. For other players it is looked up in Apple's public catalog, which gets the title, artist and album.
enum CoverArt {
    static let size = 240, piece = 960, maxPieces = 20  // must match core/connectivity/media.hpp

    struct Song: Decodable {
        var trackName: String?, artistName: String?, collectionName: String?, artworkUrl100: String?, artistId: Int?
    }
    private struct Answer: Decodable { let results: [Song] }

    /// A JPEG, or nil when the right cover is not to be found. No cover is better than a wrong one.
    static func find(_ track: String) async throws -> Data? {
        let t = track.components(separatedBy: "\n")
        guard t.count == 3 else { return nil }
        if let own = await onPhone(title: t[0], artist: t[1]) { return pack(own) }
        guard !t[1].isEmpty, !(t[0] + t[2]).isEmpty else { return nil }
        let names = artists(t[1])
        func pick(_ songs: [Song]) -> Song? { best(songs, title: t[0], artist: t[1], album: t[2]) }

        var songs = try await ask("search", ["term": "\(core(t[0].isEmpty ? t[2] : t[0])) \(names[names.count > 1 ? 1 : 0])", "entity": "song", "limit": "25"])
        var found = pick(songs)
        // Search misses some albums that the artist's own list has.
        if !t[2].isEmpty, found.map({ score($0, title: t[0], artists: names, album: t[2]) }) ?? 0 < 7 {
            for name in names.prefix(2) {
                let people = try await ask("search", ["term": name, "entity": "musicArtist", "limit": "10"])
                guard let id = people.first(where: { plain($0.artistName ?? "") == plain(name) })?.artistId else { continue }
                songs += try await ask("lookup", ["id": String(id), "entity": "album", "limit": "200"])
                found = pick(songs)
                break
            }
        }
        guard let art = found?.artworkUrl100,
              let picture = URL(string: art.replacingOccurrences(of: "100x100bb", with: "300x300bb")), picture.scheme == "https",
              let image = UIImage(data: try await load(picture))?.cgImage else { return nil }
        return pack(image)
    }

    /// Lets the Music app's own artwork be read. iOS asks once.
    static func askForMusic() { MPMediaLibrary.requestAuthorization { _ in } }

    /// The Music app keeps its last song while another app plays, so the song has to be the same one.
    @MainActor private static func onPhone(title: String, artist: String) -> CGImage? {
        guard MPMediaLibrary.authorizationStatus() == .authorized, !plain(title).isEmpty,
              let item = MPMusicPlayerController.systemMusicPlayer.nowPlayingItem,
              plain(item.title ?? "").hasPrefix(plain(title)), plain(item.artist ?? "").hasPrefix(plain(artist)) else { return nil }
        return item.artwork?.image(at: CGSize(width: 600, height: 600))?.cgImage
    }

    private static func ask(_ path: String, _ query: [String: String]) async throws -> [Song] {
        var u = URLComponents(string: "https://itunes.apple.com/\(path)")
        u?.queryItems = (query.map { URLQueryItem(name: $0.key, value: $0.value) }) + [URLQueryItem(name: "country", value: Locale.current.region?.identifier ?? "US")]
        guard let url = u?.url else { return [] }
        return try JSONDecoder().decode(Answer.self, from: await load(url)).results
    }

    private static func load(_ url: URL) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    static func best(_ songs: [Song], title: String, artist: String, album: String) -> Song? {
        let names = artists(artist)
        var found: (song: Song, score: Int)?
        for s in songs {
            let n = score(s, title: title, artists: names, album: album)
            if n > found?.score ?? 0 { found = (s, n) }
        }
        return found?.song
    }

    /// 0 unless one of the artists matches, and the album too. Without an album, the title has to be the same.
    private static func score(_ s: Song, title: String, artists: [String], album: String) -> Int {
        let by = plain(s.artistName ?? "")
        guard !by.isEmpty, artists.contains(where: { !plain($0).isEmpty && (by.contains(plain($0)) || plain($0).contains(by)) }) else { return 0 }
        let sameTitle = !title.isEmpty && plain(core(s.trackName ?? "")) == plain(core(title))
        if album.isEmpty { return sameTitle ? 1 : 0 }
        let a = plain(s.collectionName ?? ""), b = plain(album)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        let x = plain(core(s.collectionName ?? "")), y = plain(core(album))
        let level = a == b ? 3 : x == y ? 2 : min(x.count, y.count) >= 4 && (x.hasPrefix(y) || y.hasPrefix(x)) ? 1 : 0
        return level == 0 ? 0 : level * 3 + (sameTitle ? 2 : 0)
    }

    /// The whole text first: "Tyler, The Creator" is one artist, "Drake, 21 Savage" are two.
    private static func artists(_ s: String) -> [String] {
        let each = s.components(separatedBy: ", ")
        return each.count > 1 ? [s] + each : [s]
    }

    /// Spotify adds "- Remastered 2011" or "(feat. ...)", which Apple's search does not find.
    static func core(_ s: String) -> String {
        let short = s.replacingOccurrences(of: #"\s*[(\[][^)\]]*[)\]]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+-\s.*$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return short.isEmpty ? s : short
    }

    private static func plain(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).filter { $0.isLetter || $0.isNumber }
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
