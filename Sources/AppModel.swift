import SwiftUI

struct Toast: Equatable { let text: String; let tone: String }

enum Cover: String, Identifiable {
    case control, pair, explore, remote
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

    init(link: Link? = Link()) {
        self.link = link
        link?.onChange = { [weak self] in self?.refresh() }
        refresh()
    }

    private func refresh() {
        if demo { state = mock.state(active); return }
        // Real hardware: only the Bluetooth link, its signal and the ANCS permission are known today.
        var real = DeviceState()
        real.conn = link?.conn ?? .unpaired
        real.rssi = link?.rssi
        real.perms = ["ancs": link?.ancsAllowed ?? false]
        real.telemetry = false
        real.lastSync = "Not reported"
        state = real
    }
    func readSignal() { if !demo { link?.readSignal() } }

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
    }
    private func resetPrefs() {
        prefs = [:]
        UserDefaults.standard.removeObject(forKey: "prefs")
    }

    func mainToggle(_ page: Page) -> Row? { page.sections.first?.rows.first { $0.t == "toggle" } }
    func status(_ page: Page) -> (text: String, tone: String) {
        state.integrationStatus(page, on: mainToggle(page).map { toggle($0).wrappedValue } ?? true)
    }

    func toggleScenario(_ s: Scenario) {
        if active.contains(s.id) && s.group != "link" { active.remove(s.id); return }
        var next = active.subtracting(mock.scenarios.filter { $0.group == s.group }.map(\.id))
        next.insert(s.id)
        active = next
    }

    // MARK: Actions

    /// Nothing here reaches hardware yet, and the text must never suggest it did.
    func finish(_ done: String) {
        guard demo else { toast = Toast(text: "Needs a Pocket update", tone: "warn"); return }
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
            if demo { active = active.subtracting(["connected"]).union(["unpaired"]) } else { link?.forget() }
            resetPrefs()
            toast = Toast(text: "Pocket forgotten", tone: "ok")
        case "resetPrefs":
            resetPrefs()
            toast = Toast(text: "Preferences reset", tone: "ok")
        case "openSettings":
            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        case "sendNote": draft = .note
        case "sendLink": draft = .link
        case "draft": draft = .message
        case "sendDocument":
            if !state.sd { toast = Toast(text: "Pocket has no memory card", tone: "bad") }
            else if state.sdFree < 1 { toast = Toast(text: "Not enough space on Pocket", tone: "bad") }
            else { finish("Document sent") }
        case "syncNow": finish("Synced")
        case "locate": finish("Playing a sound")
        case "refresh": finish("Pocket refreshed")
        case "shortcut": finish("Shortcut opened")
        case "media": finish("Sent to Music")
        case "reviewUpdate": toast = Toast(text: "Updates install from your computer", tone: "")
        default: finish("Done")
        }
    }

    func lockPocket() {
        finish("Pocket locked")
        if demo, state.outcome == "ok" { active = active.subtracting(["unlocked"]).union(["locked"]) }
    }
}
