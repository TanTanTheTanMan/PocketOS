import Foundation

/// PocketLink channel, version 1. Must match core/connectivity/phone_channel.hpp.
enum Message: UInt8 {
    case hello = 1, note = 2, open = 3, key = 4, light = 5, text = 6, url = 7, weather = 8, agenda = 9, dotState = 10, dotReply = 11, cover = 12
    case mapTile = 13, mapRoute = 14, mapPosition = 15, mapPlaces = 16
    case macroKeys = 17, webPage = 18, updateOffer = 19, updateData = 20
}

enum Reply: UInt8, Error {
    case ok = 0, rejected = 1, locked = 2, unsupported = 3, malformed = 4, noAnswer = 255
}

enum Channel {
    static let version: UInt8 = 1, status: UInt8 = 0x81, result: UInt8 = 0x82, ask: UInt8 = 0x83, dot: UInt8 = 0x84, coverWanted: UInt8 = 0x85, ring: UInt8 = 0x86, mapAsk: UInt8 = 0x87, webAsk: UInt8 = 0x88, updateTell: UInt8 = 0x89
    static let maxText = 1000, maxFrame = 180

    static func frames(_ type: Message, request: UInt8, payload: Data, limit: Int) -> [Data] {
        let size = max(1, min(maxFrame, limit) - 5)
        let count = max(1, (payload.count + size - 1) / size)
        return (0..<count).map { i in
            let part = payload.dropFirst(i * size).prefix(size)
            return Data([version, type.rawValue, request, UInt8(i), UInt8(count)]) + part
        }
    }

    /// Cuts to a byte limit without splitting a character.
    static func utf8(_ text: String, limit: Int = maxText) -> Data {
        var out = ""
        var used = 0
        for c in text {
            let n = String(c).utf8.count
            if used + n > limit { break }
            out.append(c)
            used += n
        }
        return Data(out.utf8)
    }
}

struct PocketStatus: Equatable {
    var battery = 0
    var charging = false, locked = true, sd = false, lightOn = false, control = false
    var light = 0
    var sdFreeMB = 0, sdTotalMB = 0
    var screen = "", firmware = ""

    init?(_ frame: Data) {
        let b = [UInt8](frame)
        guard b.count >= 18, b[0] == Channel.version, b[1] == Channel.status else { return nil }
        battery = Int(min(b[5], 100))
        charging = b[6] & 1 != 0
        locked = b[6] & 2 != 0
        sd = b[6] & 4 != 0
        lightOn = b[6] & 8 != 0
        control = b[6] & 16 != 0
        light = Int(min(b[7], 100))
        func u32(_ at: Int) -> Int { (0..<4).reduce(0) { $0 | Int(b[at + $1]) << (8 * $1) } }
        sdFreeMB = u32(8)
        sdTotalMB = u32(12)
        var at = 16
        func string() -> String? {
            guard at < b.count, at + 1 + Int(b[at]) <= b.count else { return nil }
            defer { at += 1 + Int(b[at]) }
            return String(decoding: b[(at + 1)..<(at + 1 + Int(b[at]))], as: UTF8.self)
        }
        guard let s = string(), let f = string() else { return nil }
        screen = s
        firmware = f
    }
}
