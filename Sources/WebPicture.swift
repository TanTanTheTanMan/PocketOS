import UIKit
import WebKit

/// The real page for Pocket's screen: pictures, colors and layout. A web view nobody sees loads it, and WebKit writes
/// it out as one long PDF, which is then cut into screens. A PDF because iOS gives no pictures of a web view while the
/// app is in the background. Cookies live in memory only, and everything goes when Pocket locks.
@MainActor final class WebPicture: NSObject, WKNavigationDelegate {
    nonisolated static let width = 540, height = 812, step = 772  // must match core/reader/web.hpp
    private static let pageWidth = 360.0, mostScreens = 40

    private(set) var address = "", title = "", screens = 0
    private var web: WKWebView?, pdf: CGPDFDocument?
    private var scale = 1.5, settled = true, failed = false

    func open(_ url: URL) async -> Bool { await show { $0.load(URLRequest(url: url, timeoutInterval: 15)) } }

    func show(_ load: (WKWebView) -> Void) async -> Bool {
        forgetPage()
        let v = web ?? make()
        web = v
        (settled, failed) = (false, false)
        load(v)
        await settle(10)
        guard !failed, !Task.isCancelled, v.url?.scheme == "https" else { v.stopLoading(); return false }
        return await write(first: true)
    }

    func forget() {
        web?.stopLoading()
        web = nil
        forgetPage()
    }
    private func forgetPage() { (pdf, address, title, screens) = (nil, "", "", 0) }

    private func make() -> WKWebView {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = .nonPersistent()
        c.mediaTypesRequiringUserActionForPlayback = .all
        c.preferences.javaScriptCanOpenWindowsAutomatically = false
        // Pages made for big screens get the phone's width too. No page may ask where you are.
        c.userContentController.addUserScript(WKUserScript(source: """
            if (!document.querySelector('meta[name=viewport]')) { const m = document.createElement('meta'); m.name = 'viewport'; m.content = 'width=device-width'; document.head?.append(m) }
            """, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        c.userContentController.addUserScript(WKUserScript(source: "Object.defineProperty(navigator, 'geolocation', { value: undefined })", injectionTime: .atDocumentStart, forMainFrameOnly: false))
        let v = WKWebView(frame: CGRect(x: 0, y: 0, width: Self.pageWidth, height: 640), configuration: c)
        v.navigationDelegate = self
        return v
    }

    private func settle(_ seconds: Double) async {
        let end = Date().addingTimeInterval(seconds)
        while !settled, !Task.isCancelled, Date() < end { try? await Task.sleep(nanoseconds: 100_000_000) }
    }

    // MARK: Page to PDF

    private static let prepare = """
        if (first) {
            for (const e of document.querySelectorAll('body *')) {  // banners that float over the page
                const p = getComputedStyle(e).position;
                if (p != 'fixed' && p != 'sticky') continue;
                const r = e.getBoundingClientRect();
                if (p == 'sticky') e.style.setProperty('position', 'static', 'important');
                else if (r.top <= 10 && r.height < 160) e.style.setProperty('position', 'absolute', 'important');
                else e.style.setProperty('display', 'none', 'important');
            }
            for (const e of [document.documentElement, document.body]) if (e) { e.style.setProperty('overflow', 'visible', 'important'); e.style.setProperty('height', 'auto', 'important') }
        }
        for (const e of document.querySelectorAll('body *')) {  // a PDF leaves out masks, which would make icons solid squares
            const s = getComputedStyle(e), mask = s.webkitMaskImage;
            if (!mask || mask == 'none') continue;
            if (mask.includes('url(')) {
                e.style.setProperty('background', 'none', 'important');
                e.style.setProperty('background-image', mask, 'important');
                for (const k of ['size', 'position', 'repeat']) e.style.setProperty('background-' + k, s.getPropertyValue('-webkit-mask-' + k), 'important');
            }
            e.style.setProperty('-webkit-mask-image', 'none', 'important');
        }
        const pictures = [...document.images];
        for (const i of pictures) {  // most pages only load what is in view
            i.loading = 'eager';
            if (i.dataset.srcset && !i.srcset) i.srcset = i.dataset.srcset;
            if (i.dataset.src && (!i.src || i.src.startsWith('data:'))) i.src = i.dataset.src;
        }
        await Promise.race([new Promise(r => setTimeout(r, 3000)), Promise.all(pictures.filter(i => !i.complete).map(i => new Promise(r => { i.addEventListener('load', r); i.addEventListener('error', r) })))]);
        const d = document.documentElement;
        return [document.title, d.clientWidth, Math.max(d.scrollHeight, document.body ? document.body.scrollHeight : 0)];
        """

    private func write(first: Bool) async -> Bool {
        guard let v = web, let size = await script(Self.prepare, ["first": first], 6) as? [Any], size.count == 3,
              let wide = (size[1] as? NSNumber)?.doubleValue, let tall = (size[2] as? NSNumber)?.doubleValue, wide >= 100, tall >= 1 else { return false }
        scale = Double(Self.width) / wide
        let most = Double((Self.mostScreens - 1) * Self.step + Self.height) / scale
        let c = WKPDFConfiguration()
        c.rect = CGRect(x: 0, y: 0, width: wide, height: min(tall, most))
        let data: Data? = await Self.limited(8) { end in v.createPDF(configuration: c) { end(try? $0.get()) } }
        guard let data, let provider = CGDataProvider(data: data as CFData), let made = CGPDFDocument(provider), made.numberOfPages > 0 else { return false }
        pdf = made
        let rows = Int(Double(c.rect!.height) * scale)
        screens = max(1, (rows - Self.height + Self.step - 1) / Self.step + 1)
        title = WebText.plain(size[0] as? String ?? "", 120)
        address = String((v.url?.absoluteString ?? "").prefix(880))
        return true
    }

    private func script(_ js: String, _ arguments: [String: Any], _ seconds: Double) async -> Any? {
        guard let v = web else { return nil }
        return await Self.limited(seconds) { end in v.callAsyncJavaScript(js, arguments: arguments, in: nil, in: .defaultClient) { end(try? $0.get()) } }
    }

    private final class Once { var open = true }
    /// WebKit may never answer while the app is in the background.
    private static func limited<T>(_ seconds: Double, _ start: (@escaping (T?) -> Void) -> Void) async -> T? {
        await withCheckedContinuation { c in
            let once = Once()
            let end: (T?) -> Void = { if once.open { once.open = false; c.resume(returning: $0) } }
            start(end)
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { end(nil) }
        }
    }

    // MARK: PDF to screens

    /// \x03 title \n address \n number and count \n then two pixels a byte, as WebSession reads it.
    func screen(_ n: Int) -> Data? {
        let n = min(max(0, n), screens - 1)
        guard let gray = pixels(n) else { return nil }
        return Data("\u{3}\(title)\n\(address)\n\(n) \(screens)\n".utf8) + Self.nibbles(gray)
    }

    func pixels(_ n: Int) -> [UInt8]? {
        guard let pdf else { return nil }
        let (w, h) = (Self.width, Self.height)
        var gray = [UInt8](repeating: 255, count: w * h)
        let drawn = gray.withUnsafeMutableBytes { raw -> Bool in
            guard let c = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            c.interpolationQuality = .high
            var top = -Double(n * Self.step)  // where the PDF page starts, in pixels from the top of this screen
            for i in 1...pdf.numberOfPages {  // very long pages come in several parts
                guard let page = pdf.page(at: i) else { continue }
                let box = page.getBoxRect(.mediaBox), tall = Double(box.height) * scale
                if top < Double(h), top + tall > 0 {
                    c.saveGState()
                    c.translateBy(x: 0, y: Double(h) - top - tall)
                    c.scaleBy(x: scale, y: scale)
                    c.translateBy(x: -box.minX, y: -box.minY)
                    c.clip(to: box)
                    c.drawPDFPage(page)
                    c.restoreGState()
                }
                top += tall
            }
            return true
        }
        return drawn ? gray : nil
    }

    /// 16 grays, two pixels a byte. Blocks that are mostly light with few middle grays are text, which needs only some
    /// levels: that is a quarter less to send. Pictures keep them all.
    nonisolated static func nibbles(_ gray: [UInt8]) -> Data {
        let few: [UInt8] = [0, 0, 0, 5, 5, 5, 5, 5, 10, 10, 10, 10, 10, 14, 14, 15], block = 20
        var level = gray.map { UInt8((Int($0) * 15 + 127) / 255) }
        for by in stride(from: 0, to: height, by: block) {
            let rows = by..<min(height, by + block)
            for bx in stride(from: 0, to: width, by: block) {
                var count = [Int](repeating: 0, count: 16)
                for y in rows { for x in bx..<(bx + block) { count[Int(level[y * width + x])] += 1 } }
                let all = rows.count * block
                let text = max(count[13], count[14], count[15]) * 20 >= all * 7 && count[1...12].reduce(0, +) * 4 < all
                guard text || count[0] * 10 >= all * 9 else { continue }
                for y in rows { for x in bx..<(bx + block) { level[y * width + x] = few[Int(level[y * width + x])] } }
            }
        }
        return Data((0..<(level.count / 2)).map { level[$0 * 2] << 4 | level[$0 * 2 + 1] })
    }

    // MARK: Taps

    private static let press = """
        const area = r => r.width * r.height, found = [];
        for (const e of document.querySelectorAll('a[href],button,input,select,textarea,label,summary,[onclick],[role=button],[role=link],[role=tab],[role=menuitem],[contenteditable=true]')) {
            const parts = e.tagName == 'A' || e.tagName == 'BUTTON' ? [e, ...e.querySelectorAll('img,svg,div,h2,h3,span')] : [e];
            for (const p of parts) for (const r of p.getClientRects()) {
                if (!area(r)) continue;
                const dx = Math.max(r.left + scrollX - x, x - r.right - scrollX, 0), dy = Math.max(r.top + scrollY - y, y - r.bottom - scrollY, 0);
                if (dx <= 8 && dy <= 6) found.push({ e, far: dx + dy, area: area(r) });
            }
        }
        const best = found.filter(f => getComputedStyle(f.e).visibility != 'hidden').sort((a, b) => a.far - b.far || a.area - b.area)[0];
        if (!best) return '';
        const e = best.e;
        if (e.tagName == 'TEXTAREA' || e.tagName == 'SELECT' || e.isContentEditable || (e.tagName == 'INPUT' && !['submit', 'button', 'checkbox', 'radio', 'image', 'reset'].includes(e.type))) return 'field';
        if (e.tagName == 'A' && /^https?:/.test(e.href)) {
            if (e.hash.length > 1 && e.href.split('#')[0] == location.href.split('#')[0]) {
                const to = document.getElementById(decodeURIComponent(e.hash.slice(1)));
                if (to) return 'at ' + (to.getBoundingClientRect().top + scrollY);
            } else if (!e.href.endsWith('#')) return 'go ' + e.href;
        }
        e.click();
        return 'hit';
        """

    /// What is at this place: pixels from the page's left and top, as Pocket shows it.
    func tap(x: Int, y: Int) async -> Data? {
        let nothing = Data("!".utf8), was = address, shown = y / Self.step
        guard let did = await script(Self.press, ["x": Double(x) / scale, "y": Double(y) / scale], 4) as? String, !did.isEmpty else { return nothing }
        if did == "field" { return Data("!Typing into a page isn't possible yet.".utf8) }
        if did.hasPrefix("at "), let to = Double(did.dropFirst(3)) { return screen(Int(max(0, to * scale)) / Self.step) }
        if did.hasPrefix("go ") {
            guard let base = web?.url, let s = WebText.link(String(did.dropFirst(3)), base), let url = URL(string: s) else { return nothing }
            return await open(url) ? screen(0) : nil
        }
        try? await Task.sleep(nanoseconds: 1_000_000_000)  // the page's own script is at work
        await settle(8)
        guard !failed, await write(first: false) else { return nil }
        return screen(address == was ? shown : 0)
    }

    // MARK: Navigation

    func webView(_ v: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let main = action.targetFrame?.isMainFrame ?? true
        decisionHandler(!main || ["https", "about"].contains(action.request.url?.scheme ?? "") ? .allow : .cancel)
    }
    func webView(_ v: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let type = response.response.mimeType ?? "text/html"
        decisionHandler(!response.isForMainFrame || type.hasPrefix("text/") || type.contains("html") ? .allow : .cancel)
    }
    func webView(_ v: WKWebView, didStartProvisionalNavigation n: WKNavigation!) { settled = false }
    func webView(_ v: WKWebView, didFinish n: WKNavigation!) { settled = true }
    func webView(_ v: WKWebView, didFail n: WKNavigation!, withError e: Error) { settled = true }  // what came in can still be shown
    func webView(_ v: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) {
        if (e as NSError).code != NSURLErrorCancelled { failed = true }
        settled = true
    }
    func webViewWebContentProcessDidTerminate(_ v: WKWebView) { (settled, failed) = (true, true); web = nil }
}
