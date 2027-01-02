import EventKit
import SwiftUI

struct Toast: Equatable { let text: String; let tone: String }

enum Cover: String, Identifiable {
    case control, pair, explore
    var id: String { rawValue }
}

struct Draft: Identifiable {
    let id: String
    let title: String, placeholder: String, button: String, done: String
    static let note = Draft(id: "note", title: "New note", placeholder: "Write something", button: "Send", done: "Note sent")
    static let link = Draft(id: "link", title: "Send a link", placeholder: "https://", button: "Send", done: "Link sent")
    static let message = Draft(id: "message", title: "New message", placeholder: "Message", button: "Open in Messages", done: "Draft opened")
}

final class AppModel: ObservableObject {
    let catalog = Shared.catalog()
    let mock = MockDevice()

    @Published private(set) var state = DeviceState()
    @Published var demo = UserDefaults.standard.bool(forKey: "demo") {
        didSet { UserDefaults.standard.set(demo, forKey: "demo"); refresh() }
    }
    @Published var active: Set<String> = ["connected"] { didSet { refresh() } }
    @Published private(set) var prefs = UserDefaults.standard.dictionary(forKey: "prefs") ?? [:]
    @Published var toast: Toast?
    @Published var cover: Cover?
    @Published var draft: Draft?

    private let link: Link?
    private let weather = WeatherSync()
    private var weatherSent: Date?
    private var weatherBusy = false
    private let agenda = AgendaSync()
    private var agendaSent: Date?
    private var agendaBusy = false, agendaAgain = false
    private var wasLinked = false
    private let slack = SlackRelay()
    private var repliesBusy = false
    private var repliesSent: [DotReply] = []
    @Published var slackSheet = false
    @Published var keysSheet = false
    @Published var updateSheet = false
    let updater = MainActor.assumeIsolated { Updater() }
    private let browser = Browser()
    private let pageView = MainActor.assumeIsolated { WebPicture() }
    private var webJob: Task<Void, Never>?
    private var coverID: UInt8?
    private let ringer = Ringer()
    private let maps = Maps()

    init(link: Link? = Link()) {
        self.link = link
        link?.onChange = { [weak self] in self?.refresh() }
        link?.onAsk = { [weak self] what in
            if what == .weather { self?.syncWeather(force: true) }
            if what == .agenda { self?.syncAgenda() }
            if what == .dotReply { self?.syncReplies() }
        }
        link?.onRing = { [weak self] on in
            self?.ringer.ring(on)
            if on { self?.toast = Toast(text: "Pocket is looking for this iPhone", tone: "ok") }
        }
        link?.onMap = { [weak self] text in Task { @MainActor in self?.maps.ask(text) } }
        link?.onWeb = { [weak self] text in Task { @MainActor in self?.openPage(text) } }
        link?.onUpdate = { [weak self] text in Task { @MainActor in self?.updater.told(text) } }
        MainActor.assumeIsolated { updater.send = { [weak self] type, data in await self?.reply(type, data) ?? .noAnswer } }
        maps.send = { [weak self] type, data in
            await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                guard let link = self?.link else { return c.resume(returning: false) }
                link.send(type, data) { c.resume(returning: $0 == .ok) }
            }
        }
        link?.onCover = { [weak self] in self?.sendCover($0, track: $1) }
        link?.onDot = { [weak self] in self?.relay($0) }
        agenda.onChange = { [weak self] in self?.refresh(); self?.syncAgenda() }
        weather.onChange = { [weak self] in self?.refresh(); self?.syncWeather() }
        refresh()
    }

    private func refresh() {
        if demo { state = mock.state(active); return }
        var real = DeviceState()
        real.conn = link?.conn ?? .unpaired
        real.rssi = link?.rssi
        real.perms = ["ancs": link?.ancsAllowed ?? false, "location": weather.allowed,
                      "calendar": AgendaSync.allowed(.event), "reminders": AgendaSync.allowed(.reminder)]
        real.live = true
        if let s = link?.status, real.conn == .connected {
            real.battery = s.battery
            real.charging = s.charging
            real.locked = s.locked
            real.sd = s.sd
            real.sdFree = (Double(s.sdFreeMB) / 1024 * 10).rounded() / 10
            real.sdTotal = (Double(s.sdTotalMB) / 1024).rounded()
            real.firmware = s.firmware
            real.control = s.control
            real.screen = s.screen
            real.light = s.lightOn ? s.light : 0
            real.lastSync = "Live"
        } else {
            real.telemetry = false
            real.lastSync = "Not reported"
        }
        state = real
        if real.linked && !wasLinked { DispatchQueue.main.async { [weak self] in self?.syncWeather(force: true); self?.syncAgenda() } }
        if !real.linked { repliesSent = [] }  // Pocket may have restarted
        if !real.linked && wasLinked { Task { @MainActor in maps.disconnected() } }
        wasLinked = real.linked
    }
    /// The app came to the front: you found the phone, and iOS can show its location question.
    @MainActor func opened() { ringer.ring(false); maps.opened() }
    func readSignal() { if !demo { link?.readSignal() } }

    // MARK: Real device

    /// Sends to Pocket and reports what Pocket answered, never what we hoped.
    func send(_ type: Message, _ text: String = "", done: String? = nil) {
        send(type, Channel.utf8(text), done: done)
    }
    func send(_ type: Message, _ payload: Data, done: String? = nil) {
        guard let link else { return }
        link.send(type, payload) { [weak self] reply in
            guard let self else { return }
            switch reply {
            case .ok: if let done { self.toast = Toast(text: done, tone: "ok") }
            case .locked: self.toast = Toast(text: "Unlock Pocket first", tone: "warn")
            case .rejected:
                let note = type == .note || type == .url
                self.toast = Toast(text: note ? "Pocket's note list is full. Dismiss some there."
                    : self.state.control == false ? "Turn on Phone control on Pocket" : "Pocket can't do that right now", tone: "warn")
            case .noAnswer: self.toast = Toast(text: "Pocket didn't answer", tone: "bad")
            default: self.toast = Toast(text: "Pocket didn't understand that", tone: "bad")
            }
        }
    }
    func submit(_ draft: Draft, _ text: String) {
        if demo { finish(draft.done); return }
        switch draft.id {
        case "note": send(.note, text, done: draft.done)
        case "link": send(.url, text, done: draft.done)
        case "type": send(.text, Channel.utf8(text, limit: 200), done: draft.done)
        default: finish(draft.done)
        }
    }
    // MARK: ChatGPT dot, through Slack

    var slackReady: Bool { slack.account != nil }

    /// What went wrong, or nil.
    func connectSlack(token: String, link: String) async -> String? {
        do { try await slack.connect(token: token, link: link) } catch { return (error as? SlackRelay.Failure)?.text ?? "That didn't work" }
        await MainActor.run { toast = Toast(text: "Dot connected", tone: "ok"); objectWillChange.send() }
        return nil
    }
    func disconnectSlack() {
        slack.forget()
        repliesSent = []
        objectWillChange.send()
        toast = Toast(text: "Dot disconnected", tone: "ok")
    }

    /// Off until you connect Slack here. After that, sending on Pocket is the confirmation.
    private func relay(_ m: DotMessage) {
        let tell = { [weak self] (s: DotMessage.State) in self?.link?.send(.dotState, Data([m.id, s.rawValue])) { _ in } }
        guard slackReady else { tell(.notSetUp); return }
        tell(.onPhone)
        let time = UIApplication.shared.beginBackgroundTask()
        Task { @MainActor in
            defer { UIApplication.shared.endBackgroundTask(time) }
            do {
                try await slack.post(m.text)
                tell(.sent)
            } catch {
                tell(.failed)
                toast = Toast(text: (error as? SlackRelay.Failure)?.text ?? "Slack didn't take it", tone: "bad")
            }
        }
    }

    /// Pocket asks while its dot screen is open, so nothing is polled otherwise.
    private func syncReplies() {
        guard slackReady, state.linked, !repliesBusy else { return }
        repliesBusy = true
        let time = UIApplication.shared.beginBackgroundTask()
        Task { @MainActor in
            defer { repliesBusy = false; UIApplication.shared.endBackgroundTask(time) }
            guard let found = try? await slack.replies() else { return }
            for r in found where !repliesSent.contains(r) {
                let reply = await withCheckedContinuation { (c: CheckedContinuation<Reply, Never>) in
                    guard let link else { return c.resume(returning: .noAnswer) }
                    link.send(.dotReply, r.payload) { c.resume(returning: $0) }
                }
                guard reply == .ok else { return }
                repliesSent = (repliesSent + [r]).suffix(30)
            }
        }
    }

    // MARK: Album cover

    /// Pocket asks while Now Playing is open there.
    private func sendCover(_ id: UInt8, track: String) {
        coverID = id
        let time = UIApplication.shared.beginBackgroundTask()
        Task { @MainActor in
            defer { UIApplication.shared.endBackgroundTask(time) }
            let pieces: [Data]
            do { pieces = try await CoverArt.find(track).map { CoverArt.pieces($0, id: id) } ?? [Data([id])] }
            catch { return }  // no internet: Pocket asks again
            for piece in pieces where coverID == id {
                let reply = await withCheckedContinuation { (c: CheckedContinuation<Reply, Never>) in
                    guard let link else { return c.resume(returning: .noAnswer) }
                    link.send(.cover, piece) { c.resume(returning: $0) }
                }
                guard reply == .ok else { return }
            }
        }
    }

    private func reply(_ type: Message, _ data: Data) async -> Reply {
        await withCheckedContinuation { (c: CheckedContinuation<Reply, Never>) in
            guard let link else { return c.resume(returning: .noAnswer) }
            DispatchQueue.main.async { link.send(type, data) { c.resume(returning: $0) } }
        }
    }

    /// "<number> <address or words>". A new request ends the one before.
    @MainActor private func openPage(_ text: String) {
        let parts = text.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, let id = UInt8(parts[0]) else { return }
        webJob?.cancel()
        let time = UIApplication.shared.beginBackgroundTask()
        webJob = Task { @MainActor in
            defer { UIApplication.shared.endBackgroundTask(time) }
            let want = String(parts[1])
            guard let page = await (want.first == "\u{1}" ? view(want.dropFirst()) : browser.page(want)), !Task.isCancelled else { return }
            let pieces = Maps.pieces(page, id: id)
            var next = 0, together = 3, misses = 0  // Pocket holds about three pieces at a time
            while next < pieces.count, misses < 4, !Task.isCancelled {
                let sent = pieces[next..<min(next + together, pieces.count)].map { piece in Task { @MainActor in await reply(.webPage, piece) } }
                var good = true
                for s in sent { if await s.value != .ok { good = false } else if good { next += 1 } }
                if !good { misses += 1; together = 1 }
            }
        }
    }

    /// Pocket's picture browser. O opens, S wants a screen of that page, T taps on it, X forgets it.
    /// When a page can't be drawn, its text goes instead.
    @MainActor private func view(_ want: Substring) async -> Data? {
        let rest = String(want.dropFirst())
        func draw(_ address: String) async -> Bool {
            guard let url = Browser.address(address) else { return false }
            return await pageView.open(url)
        }
        switch want.first {
        case "O":
            return await draw(rest) ? StreetTile.pack(pageView.screen(0) ?? Data()) : await browser.page(rest)
        case "S", "T":
            let taps = want.first == "T", parts = rest.split(separator: " ", maxSplits: taps ? 2 : 1).map(String.init)
            guard parts.count == (taps ? 3 : 2), let a = Int(parts[0]), let address = parts.last else { return nil }
            if pageView.address != address, await !draw(address) { return await browser.page(address) }  // iOS may have ended the app in between
            guard taps else { return pageView.screen(a).flatMap(StreetTile.pack) }
            guard let y = Int(parts[1]) else { return nil }
            return StreetTile.pack(await pageView.tap(x: a, y: y) ?? Data("!That didn't open.".utf8))
        default:
            pageView.forget()
            return nil
        }
    }

    func sendKeys(_ keys: [MacroKey]) {
        if demo { finish("Keys sent"); return }
        send(.macroKeys, MacroKey.message(keys), done: "Accept them on Pocket")
    }

    func setLight(_ level: Double) {
        if demo { set("backlight", level); return }
        send(.light, Data([UInt8((min(1, max(0, level)) * 100).rounded())]))
    }
    func finishPairing() { link?.openChannel() }

    // MARK: Weather

    private var weatherOn: Bool { prefs["wx.enabled"] as? Bool ?? false }

    /// At most every 30 minutes by itself; at once when you or Pocket ask.
    func syncWeather(force: Bool = false, tell: Bool = false) {
        guard !demo, weatherOn, state.linked, !weatherBusy,
              force || weatherSent.map({ Date().timeIntervalSince($0) > 1800 }) ?? true else { return }
        weatherBusy = true
        let fahrenheit = (prefs["wx.unit"] as? String ?? "Fahrenheit") == "Fahrenheit"
        let foreground = UIApplication.shared.applicationState == .active
        // iOS gives a few seconds when Pocket wakes the app over Bluetooth.
        let time = UIApplication.shared.beginBackgroundTask()
        Task { @MainActor in
            defer { weatherBusy = false; UIApplication.shared.endBackgroundTask(time) }
            guard let text = await weather.forecast(fahrenheit: fahrenheit, foreground: foreground) else {
                if tell { toast = Toast(text: "Couldn't get the weather", tone: "bad") }
                return
            }
            let reply = await withCheckedContinuation { (c: CheckedContinuation<Reply, Never>) in
                guard let link else { return c.resume(returning: .noAnswer) }
                link.send(.weather, Channel.utf8(text)) { c.resume(returning: $0) }
            }
            if reply == .ok { weatherSent = Date(); objectWillChange.send() }
            if tell { toast = reply == .ok ? Toast(text: "Weather is on Pocket", tone: "ok") : Toast(text: "Pocket didn't take it", tone: "bad") }
        }
    }

    // MARK: Calendar and reminders

    private func days(_ key: String, _ fallback: String) -> Int {
        ["Today": 1, "3 days": 3, "7 days": 7, "Due today": 1, "Due this week": 7, "All open": 0][prefs[key] as? String ?? fallback] ?? 1
    }

    /// Runs when linked, when something changes in Calendar or Reminders, and when Pocket asks.
    func syncAgenda(tell: Bool = false, clear: Bool = false) {
        let events = flag("cal.enabled"), reminders = flag("rem.enabled")
        guard !demo, state.linked, events || reminders || clear else { return }
        if agendaBusy { agendaAgain = true; return }
        agendaBusy = true
        let time = UIApplication.shared.beginBackgroundTask()
        Task { @MainActor in
            let text = await agenda.summary(eventDays: events ? days("cal.range", "Today") : nil, reminderDays: reminders ? days("rem.scope", "Due today") : nil)
            let reply = await withCheckedContinuation { (c: CheckedContinuation<Reply, Never>) in
                guard let link else { return c.resume(returning: .noAnswer) }
                link.send(.agenda, Channel.utf8(text)) { c.resume(returning: $0) }
            }
            if reply == .ok { agendaSent = Date(); objectWillChange.send() }
            if tell { toast = reply == .ok ? Toast(text: "Today is on Pocket", tone: "ok") : reply == .unsupported ? Toast(text: "Update Pocket first", tone: "warn") : Toast(text: "Pocket didn't take it", tone: "bad") }
            agendaBusy = false
            UIApplication.shared.endBackgroundTask(time)
            if agendaAgain { agendaAgain = false; syncAgenda() }
        }
    }

    /// Asks iOS the first time; after a no, only the Settings app can change it.
    func allow(_ permission: String?) {
        if !demo, permission == "calendar", AgendaSync.undecided(.event) { agenda.requestPermission(.event) }
        else if !demo, permission == "reminders", AgendaSync.undecided(.reminder) { agenda.requestPermission(.reminder) }
        else { perform(permission == "location" ? "allowLocation" : "openSettings") }
    }

    // MARK: Preferences

    func toggle(_ row: Row) -> Binding<Bool> {
        Binding(get: { self.prefs[row.key ?? ""] as? Bool ?? row.default ?? false },
                set: { self.set(row.key ?? "", $0) })
    }
    func choice(_ row: Row) -> Binding<String> {
        Binding(get: { self.prefs[row.key ?? ""] as? String ?? row.options?.first ?? "" },
                set: { self.set(row.key ?? "", $0) })
    }
    func flag(_ key: String) -> Bool { prefs[key] as? Bool ?? false }
    func set(_ key: String, _ value: Any) {
        prefs[key] = value
        UserDefaults.standard.set(prefs, forKey: "prefs")
        if key == "wx.enabled", value as? Bool == false { weather.forget(); weatherSent = nil }
        if key.hasPrefix("cal.") || key.hasPrefix("rem.") { syncAgenda(tell: true, clear: true) }  // turning off clears Pocket
        if key.hasPrefix("wx.") { syncWeather(force: true, tell: key == "wx.enabled") }
    }
    private func resetPrefs() {
        prefs = [:]
        UserDefaults.standard.removeObject(forKey: "prefs")
    }

    func mainToggle(_ page: Page) -> Row? { page.sections.first?.rows.first { $0.t == "toggle" } }
    func status(_ page: Page) -> (text: String, tone: String) {
        if page.id == "weather", !demo, weatherOn, state.linked, weather.allowed, let sent = weatherSent {
            return ("Sent \(sent.formatted(date: .omitted, time: .shortened))", "ok")
        }
        if ["calendar", "reminders"].contains(page.id), !demo, state.linked, let p = page.permission, state.allowed(p),
           flag(page.id == "calendar" ? "cal.enabled" : "rem.enabled"), let sent = agendaSent {
            return ("Sent \(sent.formatted(date: .omitted, time: .shortened))", "ok")
        }
        return state.integrationStatus(page, on: mainToggle(page).map { toggle($0).wrappedValue } ?? true)
    }

    func toggleScenario(_ s: Scenario) {
        if active.contains(s.id) && s.group != "link" { active.remove(s.id); return }
        var next = active.subtracting(mock.scenarios.filter { $0.group == s.group }.map(\.id))
        next.insert(s.id)
        active = next
    }

    // MARK: Actions

    /// Demo result, or an honest no for features Pocket does not have yet.
    func finish(_ done: String) {
        guard demo else { toast = Toast(text: "Not available yet", tone: "warn"); return }
        switch state.outcome {
        case "failed": toast = Toast(text: "That didn't go through", tone: "bad")
        case "expired": toast = Toast(text: "That timed out. Nothing changed.", tone: "warn")
        default: toast = Toast(text: "\(done) · demo", tone: "ok")
        }
    }

    func perform(_ action: String) {
        switch action {
        case "pair":
            cover = .pair
            if !demo { link?.pair(); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [weak self] in
                guard let self, self.cover == .pair, self.demo else { return }
                self.active = self.active.subtracting(["unpaired"]).union(["connected"])
            }
        case "forget":
            if demo { active = active.subtracting(["connected"]).union(["unpaired"]) } else { link?.forget(); slack.forget() }
            resetPrefs()
            toast = Toast(text: "Pocket forgotten", tone: "ok")
        case "resetPrefs":
            resetPrefs()
            toast = Toast(text: "Preferences reset", tone: "ok")
        case "allowLocation" where weather.undecided: weather.requestPermission()
        case "updateWeather": demo ? finish("Weather sent") : syncWeather(force: true, tell: true)
        case "openSettings", "allowLocation":
            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        case "sendNote": draft = .note
        case "sendLink": draft = .link
        case "draft": draft = .message
        case "dot": demo ? finish("Dot connected") : (slackSheet = true)
        case "sendDocument":
            if !state.sd { toast = Toast(text: "Pocket has no memory card", tone: "bad") }
            else if state.sdFree < 1 { toast = Toast(text: "Not enough space on Pocket", tone: "bad") }
            else { finish("Document sent") }
        case "syncNow": demo ? finish("Synced") : send(.hello, done: "Up to date")
        case "locate": finish("Playing a sound")
        case "refresh": demo ? finish("Pocket refreshed") : send(.key, "refresh", done: "Pocket refreshed")
        case "shortcut": finish("Shortcut opened")
        case "updateAgenda": demo ? finish("Today sent") : syncAgenda(tell: true)
        case "media": finish("Sent to Music")
        case "reviewUpdate": demo ? finish("Update sent") : (updateSheet = true)
        case "keys": keysSheet = true
        default: finish("Done")
        }
    }

    func lockPocket() {
        if !demo { send(.key, "lock", done: "Pocket locked"); return }
        finish("Pocket locked")
        if demo, state.outcome == "ok" { active = active.subtracting(["unlocked"]).union(["locked"]) }
    }
}
