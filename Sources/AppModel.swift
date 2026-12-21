import SwiftUI

final class AppModel: ObservableObject {
    let catalog = Shared.catalog()
    let mock = MockDevice()

    @Published private(set) var state = DeviceState()
    @Published var demo = UserDefaults.standard.bool(forKey: "demo") {
        didSet { UserDefaults.standard.set(demo, forKey: "demo"); refresh() }
    }
    @Published var active: Set<String> = ["connected"] { didSet { refresh() } }
    @Published private(set) var prefs = UserDefaults.standard.dictionary(forKey: "prefs") ?? [:]
    @Published var message: String?

    private let link: Link?

    init(link: Link? = Link()) {
        self.link = link
        link?.onChange = { [weak self] in self?.refresh() }
        refresh()
    }

    private func refresh() {
        if demo { state = mock.state(active); return }
        // Real hardware: only the Bluetooth link and ANCS permission are known today.
        var real = DeviceState()
        real.conn = link?.conn ?? .unpaired
        real.perms = ["ancs": link?.ancsAllowed ?? false]
        real.telemetry = false
        real.lastSync = "Not reported"
        state = real
    }

    func toggle(_ row: Row) -> Binding<Bool> {
        Binding(get: { self.prefs[row.key ?? ""] as? Bool ?? row.default ?? false },
                set: { self.set(row.key ?? "", $0) })
    }
    func choice(_ row: Row) -> Binding<String> {
        Binding(get: { self.prefs[row.key ?? ""] as? String ?? row.options?.first ?? "" },
                set: { self.set(row.key ?? "", $0) })
    }
    private func set(_ key: String, _ value: Any) {
        prefs[key] = value
        UserDefaults.standard.set(prefs, forKey: "prefs")
    }

    func isOn(_ page: Page) -> Bool {
        guard let row = page.sections.first?.rows.first(where: { $0.t == "toggle" }) else { return true }
        return toggle(row).wrappedValue
    }
    func status(_ page: Page) -> (text: String, tone: String) { state.integrationStatus(page, on: isOn(page)) }

    func toggleScenario(_ s: Scenario) {
        if active.contains(s.id) && s.group != "link" { active.remove(s.id); return }
        var next = active.subtracting(mock.scenarios.filter { $0.group == s.group }.map(\.id))
        next.insert(s.id)
        active = next
    }

    private func finish(_ label: String) {
        // Nothing here reaches hardware yet, and the text must never suggest it did.
        if !demo { message = "\(label) needs new Pocket firmware."; return }
        switch state.outcome {
        case "failed": message = "\(label) failed. Pocket rejected the request (demo)."
        case "expired": message = "\(label) expired. Nothing was changed (demo)."
        default: message = "\(label): done (demo)"
        }
    }

    func perform(_ action: String) {
        switch action {
        case "pair":
            if demo { active = active.subtracting(["unpaired"]).union(["connected"]) } else { link?.pair() }
        case "forget":
            if demo { active = active.subtracting(["connected"]).union(["unpaired"]) } else { link?.forget() }
            resetPrefs()
        case "resetPrefs": resetPrefs()
        case "openSettings":
            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        default: finish(action == "syncNow" ? "Sync" : "Request")
        }
    }

    private func resetPrefs() {
        prefs = [:]
        UserDefaults.standard.removeObject(forKey: "prefs")
    }
}
