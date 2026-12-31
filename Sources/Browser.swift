import Foundation

/// Fetches the page Pocket asks for and turns it into plain text. Pocket never talks to the internet itself.
/// Nothing is kept: no cookies, no cache, no history. Scripts never run.
final class Browser {
    struct Failure: Error { let text: String }
    static let mostBytes = 3 << 20, mostText = 120_000

    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.timeoutIntervalForRequest = 20
        c.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) PocketLink/1.0", "Accept": "text/html,text/plain"]
        return URLSession(configuration: c)
    }()

    /// The page as core/reader/web.hpp wants it, packed. A problem is a page too: it starts with "!".
    func page(_ want: String) async -> Data? {
        var text: Data
        do { text = try await fetch(want) } catch let f as Failure { text = Data(("!" + f.text).utf8) } catch { text = Data("!Couldn't open that. Check the address and the internet connection.".utf8) }
        if text.isEmpty { text = Data("!That page has no text.".utf8) }
        return StreetTile.pack(text)
    }

    private func fetch(_ want: String) async throws -> Data {
        guard let url = Self.address(want) else { throw Failure(text: "That is not an address.") }
        let (bytes, response) = try await session.bytes(from: url)
        guard let r = response as? HTTPURLResponse, let at = r.url, at.scheme == "https" else { throw Failure(text: "Only secure pages can be opened.") }
        let type = r.mimeType ?? "text/html"
        guard type.hasPrefix("text/") || type.contains("html") else { bytes.task.cancel(); throw Failure(text: "That is a file, not a page.") }
        guard r.statusCode < 400 else { bytes.task.cancel(); throw Failure(text: r.statusCode == 404 ? "That page is not there." : "The site refused (\(r.statusCode)).") }
        var data = Data()
        for try await b in bytes {
            data.append(b)
            if data.count >= Self.mostBytes { bytes.task.cancel(); break }
        }
        let latin = r.textEncodingName.map { ["iso-8859-1", "windows-1252", "latin1"].contains($0.lowercased()) } ?? false
        let html = latin ? String(data: data, encoding: .windowsCP1252) ?? "" : String(decoding: data, as: UTF8.self)
        return WebText(html, plain: type == "text/plain", at: at).message(at)
    }

    /// An address gets https. Anything else is a search.
    static func address(_ want: String) -> URL? {
        var s = want.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.lowercased().hasPrefix("http://") { s = "https://" + s.dropFirst(7) }
        if s.lowercased().hasPrefix("https://") { return URL(string: s) }
        if !s.contains(" "), s.contains("."), !s.hasPrefix("."), !s.hasSuffix("."), let u = URL(string: "https://" + s), u.host?.contains(".") == true { return u }
        var c = URLComponents(string: "https://html.duckduckgo.com/html/")!
        c.queryItems = [URLQueryItem(name: "q", value: s)]
        return c.url
    }
}

/// HTML to paragraphs, one a line. A heading line starts with \x01. A link is followed by its number: "Prices [4]".
struct WebText {
    private(set) var title = "", text = "", links: [(text: String, address: String)] = []
    static let mostLinks = 300

    init(_ html: String, plain: Bool = false, at base: URL) {
        if plain { for l in html.split(whereSeparator: \.isNewline) { add(String(l)); end() } }
        else {
            read(Array(html.utf8), base, menus: false)
            if text.count < 200 { let short = self; (text, links) = ("", []); read(Array(html.utf8), base, menus: true); if text.count < short.text.count { self = short } }
        }
        end()
        if title.isEmpty { title = base.host ?? "Page" }
    }

    /// Title, address, text and links as WebSession reads them.
    func message(_ at: URL) -> Data {
        guard text.contains(where: { $0.isLetter || $0.isNumber }) else { return Data() }
        var body = text
        if body.utf8.count > Browser.mostText { body = String(body.prefix(Browser.mostText)) + "\n(This page goes on.)" }
        let list = links.map { "\($0.text)\t\($0.address)" }.joined(separator: "\n")
        return Data("\(title)\n\(at.absoluteString.prefix(880))\n\(body)\u{2}\(list)".utf8)
    }

    // MARK: Lines

    private var line = "", heading = false, item = false

    private mutating func add(_ raw: String) { line += raw }
    private mutating func end() {
        let clean = Self.plain(line, 20_000)
        line = ""
        guard !clean.isEmpty else { return }  // <li><p> is still the list item
        text += (text.isEmpty ? "" : "\n") + (heading ? "\u{1}" : item ? "- " : "") + clean
        item = false
    }
    /// Pocket's fonts are ASCII.
    static func plain(_ s: String, _ limit: Int) -> String {
        var t = s
        if !t.utf8.allSatisfy({ $0 < 128 }) {
            for (from, to) in [("\u{2018}", "'"), ("\u{2019}", "'"), ("\u{201c}", "\""), ("\u{201d}", "\""), ("\u{2013}", "-"), ("\u{2014}", " - "), ("\u{2026}", "..."),
                               ("\u{a0}", " "), ("\u{20ac}", "EUR "), ("\u{a3}", "GBP "), ("\u{b0}", " deg"), ("\u{2022}", "-"), ("\u{d7}", "x")] { t = t.replacingOccurrences(of: from, with: to) }
        }
        t = t.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
        return String(decoding: StreetTile.ascii(t, limit: limit), as: UTF8.self)
    }

    // MARK: Tags

    private static let drop: Set<String> = ["script", "style", "noscript", "svg", "template", "iframe", "select", "button", "textarea", "video", "audio", "canvas", "object"]
    private static let menu: Set<String> = ["nav", "footer", "aside", "form"]
    private static let blocks: Set<String> = ["p", "div", "section", "article", "main", "header", "footer", "ul", "ol", "li", "table", "tr", "br", "hr", "blockquote", "pre",
                                              "h1", "h2", "h3", "h4", "h5", "h6", "dl", "dt", "dd", "figure", "figcaption", "form", "nav", "aside", "body", "head", "title"]

    private mutating func read(_ b: [UInt8], _ base: URL, menus: Bool) {
        var i = 0, inTitle = false, open: (address: String, from: Int)?
        func find(_ s: String, from: Int) -> Int? {
            let w = Array(s.utf8)
            var k = from
            while k + w.count <= b.count { if (0..<w.count).allSatisfy({ (b[k + $0] | (b[k + $0] >= 65 && b[k + $0] <= 90 ? 32 : 0)) == w[$0] }) { return k }; k += 1 }
            return nil
        }
        while i < b.count {
            guard b[i] == 60 else {  // text up to the next <
                var k = i
                while k < b.count, b[k] != 60 { k += 1 }
                let part = Self.entities(String(decoding: b[i..<k], as: UTF8.self))
                if inTitle { title += part } else { add(part) }
                i = k
                continue
            }
            if i + 3 < b.count, b[i + 1] == 33, b[i + 2] == 45, b[i + 3] == 45 { i = find("-->", from: i + 4).map { $0 + 3 } ?? b.count; continue }
            var k = i + 1
            let closing = k < b.count && b[k] == 47
            if closing { k += 1 }
            let from = k
            while k < b.count, (b[k] | 32 >= 97 && b[k] | 32 <= 122) || (b[k] >= 48 && b[k] <= 57) { k += 1 }
            let name = String(decoding: b[from..<k], as: UTF8.self).lowercased()
            if name.isEmpty, k < b.count, b[k] != 33, b[k] != 63 { add("<"); i += 1; continue }  // a plain "<"
            let inside = k
            var quote: UInt8 = 0
            while k < b.count, quote != 0 || b[k] != 62 {
                if quote != 0 { if b[k] == quote { quote = 0 } } else if b[k] == 34 || b[k] == 39 { quote = b[k] }
                k += 1
            }
            let attributes = b[inside..<min(k, b.count)]
            i = min(k + 1, b.count)
            if !closing, Self.drop.contains(name) || (!menus && Self.menu.contains(name)) {
                if attributes.last != 47 { i = find("</" + name, from: i) ?? i }
                continue
            }
            if name == "title" {  // the first one is the page's
                if closing { inTitle = false; title = Self.plain(title, 120) } else { inTitle = title.isEmpty }
                continue
            }
            if name == "a" {
                if let o = open {
                    open = nil
                    let shown = Self.plain(String(decoding: line.utf8.dropFirst(o.from), as: UTF8.self), 90)
                    if !shown.isEmpty, links.count < Self.mostLinks {
                        var n = links.firstIndex { $0.address == o.address } ?? -1
                        if n < 0 { links.append((shown, o.address)); n = links.count - 1 }
                        while line.last?.isWhitespace == true { line.removeLast() }
                        add(" [\(n + 1)]" + (closing ? "" : " "))
                    }
                }
                if !closing, let to = Self.link(Self.attribute("href", attributes), base) { open = (to, line.utf8.count) }
                continue
            }
            if name == "td" || name == "th" { add(" "); continue }
            guard Self.blocks.contains(name) else { continue }
            if let o = open, !Self.plain(String(decoding: line.utf8.dropFirst(o.from), as: UTF8.self), 90).isEmpty, links.count < Self.mostLinks {  // a link around whole blocks
                links.append((Self.plain(String(decoding: line.utf8.dropFirst(o.from), as: UTF8.self), 90), o.address))
                add(" [\(links.count)]")
                open = nil
            }
            end()
            if open != nil { open!.from = 0 }
            heading = !closing && name.count == 2 && name.first == "h" && name != "hr"
            if name == "li" { item = !closing }
        }
    }

    static func attribute(_ name: String, _ tag: ArraySlice<UInt8>) -> String? {
        let s = String(decoding: tag, as: UTF8.self)
        guard let r = s.range(of: "\\s\(name)\\s*=\\s*(\"[^\"]*\"|'[^']*'|[^\\s>]+)", options: [.regularExpression, .caseInsensitive]),
              let eq = s[r].firstIndex(of: "=") else { return nil }
        return entities(s[r][s.index(after: eq)...].trimmingCharacters(in: CharacterSet(charactersIn: " \n\t\r\"'")))
    }

    /// Absolute https address without a page position, or nil. Search results are unwrapped so the search site isn't told what you opened.
    static func link(_ href: String?, _ base: URL) -> String? {
        guard let href, !href.isEmpty, !href.hasPrefix("#"), let u = URL(string: href, relativeTo: base)?.absoluteURL,
              var c = URLComponents(url: u, resolvingAgainstBaseURL: true) else { return nil }
        if c.host?.hasSuffix("duckduckgo.com") == true, c.path == "/l/", let to = c.queryItems?.first(where: { $0.name == "uddg" })?.value, let real = URLComponents(string: to) { c = real }
        guard c.scheme == "https" || c.scheme == "http", c.host != nil else { return nil }
        c.scheme = "https"
        c.fragment = nil
        guard let s = c.string, s.utf8.count <= 880, s.utf8.allSatisfy({ $0 > 32 && $0 < 127 }) else { return nil }
        return s
    }

    private static let names = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "ndash": "-", "mdash": " - ", "lsquo": "'", "rsquo": "'",
                                "ldquo": "\"", "rdquo": "\"", "hellip": "...", "copy": "(c)", "reg": "(R)", "trade": "(TM)", "bull": "-", "middot": "-", "euro": "EUR ",
                                "pound": "GBP ", "deg": " deg", "times": "x", "eacute": "e", "egrave": "e", "aacute": "a", "agrave": "a", "ouml": "o", "uuml": "u", "auml": "a",
                                "ccedil": "c", "ntilde": "n", "szlig": "ss", "raquo": ">>", "laquo": "<<", "rarr": "->", "larr": "<-", "zwnj": "", "shy": ""]
    static func entities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = "", rest = Substring(s)
        while let at = rest.firstIndex(of: "&") {
            out += rest[..<at]
            rest = rest[at...]
            guard let end = rest.prefix(10).firstIndex(of: ";") else { out += "&"; rest = rest.dropFirst(); continue }
            let name = rest[rest.index(after: rest.startIndex)..<end]
            var decoded = names[String(name)]
            if name.hasPrefix("#") {
                let hex = name.dropFirst().first.map { $0 == "x" || $0 == "X" } ?? false
                decoded = UInt32(name.dropFirst(hex ? 2 : 1), radix: hex ? 16 : 10).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            }
            if let decoded { out += decoded; rest = rest[rest.index(after: end)...] } else { out += "&"; rest = rest.dropFirst() }
        }
        return out + rest
    }
}
