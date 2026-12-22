import Foundation

struct Catalog: Decodable {
    let status: [String: String]
    let integrations: [Page]
    let apps: [Page]
    let actions: [ActionItem]
    let settings: [Page]
    let hardware: Page
}
struct Page: Decodable, Identifiable {
    let id: String
    let title: String
    let icon: String?
    let status: String?
    let permission: String?
    let summary: String?
    let sample: Sample?
    let sections: [SectionDef]
}
struct Sample: Decodable {
    let title: String, subtitle: String, body: String
}
struct SectionDef: Decodable {
    let header: String
    let rows: [Row]
    let footer: String?
}
struct Row: Decodable {
    let t: String
    let label: String
    let key: String?
    let bind: String?
    let options: [String]?
    let action: String?
    let needs: String?
    let confirm: String?
    let destructive: Bool?
    let to: String?
    let `default`: Bool?
}
struct ActionItem: Decodable, Identifiable {
    let id: String
    let title: String
    let icon: String
    let status: String
    let confirm: String
    let note: String
}
struct Scenario: Identifiable {
    let id: String
    let title: String
    let group: String
    let patch: [String: Any]
}

enum Conn: String, Decodable {
    case connected, connecting, disconnected, reconnecting, unpaired, unauth
}

/// Same fields and rules as the Windows simulator (simulator/app.js).
struct DeviceState: Decodable {
    var name = "Pocket"
    var conn = Conn.unpaired
    var locked = false
    var charging = false
    var battery = 0
    var sd = false
    var sdFree = 0.0
    var sdTotal = 0.0
    var firmware = ""
    var update = false
    var syncing = false
    var perms: [String: Bool] = [:]
    var unsupported = false
    var outcome = "ok"
    var stale = false
    var lastSync = "Never"
    var rssi: Int?
    /// False on real hardware until firmware can report battery, storage, version and lock state.
    var telemetry: Bool? = true
    /// Set on real hardware. Demo data leaves these nil.
    var live: Bool?
    var control: Bool?
    var screen: String?
    var light: Int?

    static let notBuilt: Set<String> = ["contacts", "documents",
                                        "nowPlaying", "playPause", "locate", "draft", "shortcut"]
    /// Pages whose switches do not reach real hardware yet.
    static let inert: Set<String> = ["notifications", "teams", "outlook", "privacy", "home", "display", "power", "connectivity"]
    func isInert(_ page: String) -> Bool { live == true && Self.inert.contains(page) }
    /// Why the phone may not control Pocket right now. Empty means it may.
    var controlBlock: String {
        let why = blockReason("link")
        return !why.isEmpty || control != false ? why : "Turn on Phone control on Pocket"
    }

    var linked: Bool { conn == .connected }
    var known: Bool { conn != .unpaired }
    var hasTelemetry: Bool { known && telemetry != false }
    var fresh: Bool { linked && !stale }

    var connectionText: String {
        switch conn {
        case .connected: return "Connected"
        case .connecting: return "Connecting"
        case .disconnected: return "Not connected"
        case .reconnecting: return "Reconnecting"
        case .unpaired: return "No device paired"
        // Real firmware cannot authorize a phone yet, so show the plain link state there.
        case .unauth: return telemetry == false ? "Connected" : "Paired, not authorized"
        }
    }
    var connectionTone: String {
        switch conn {
        case .connected: return stale ? "warn" : "ok"
        case .connecting, .reconnecting: return "warn"
        case .unauth: return telemetry == false ? "ok" : "bad"
        case .disconnected, .unpaired: return ""
        }
    }

    func allowed(_ permission: String) -> Bool { perms[permission] ?? false }

    func isUnsupported(_ id: String?) -> Bool {
        live == true ? Self.notBuilt.contains(id ?? "")
            : unsupported && ["calendar", "weather", "nowPlaying", "playPause", "documents"].contains(id ?? "")
    }

    /// Empty string means the control is allowed.
    func blockReason(_ needs: String, item: String? = nil) -> String {
        if needs == "none" { return "" }
        if needs != "link" { return allowed(needs) ? "" : "iOS permission needed" }
        if live == true, item == "nowPlaying" { return "Open Music on Pocket" }  // it talks to iOS directly
        if isUnsupported(item) { return live == true ? "Not available yet" : "This firmware does not support it" }
        if !linked { return conn != .unauth ? "Pocket is not connected" : telemetry == false ? "Pair with a code first" : "Pocket is not authorized" }
        if locked { return "Unlock Pocket first" }
        return ""
    }

    func integrationStatus(_ page: Page, on: Bool) -> (text: String, tone: String) {
        let hasToggle = page.sections.first?.rows.contains { $0.t == "toggle" } ?? false
        if isUnsupported(page.id) { return (live == true ? "Not available yet" : "Not supported by this firmware", "") }
        if hasToggle && !on && !isInert(page.id) { return ("Off", "") }
        if let p = page.permission, !allowed(p) { return ("Permission needed", "warn") }
        if !known { return ("No device", "") }
        if !hasToggle && page.id != "time" { return (linked ? "Send when you choose" : "Waiting for Pocket", "") }
        if syncing { return ("Syncing…", "warn") }
        // Time and notifications use standard iOS services, so they work without PocketLink authorization.
        let system = page.id == "time" || page.id == "notifications"
        if !linked && !(system && conn == .unauth) { return ("Waiting for Pocket", "") }
        if stale { return ("Out of date", "warn") }
        return (telemetry == false ? "On" : "Up to date", "ok")
    }

    func value(_ bind: String) -> String {
        func live(_ v: String) -> String { !hasTelemetry ? "—" : (fresh ? v : "\(v) (last known)") }
        switch bind {
        case "name": return known ? name : "—"
        case "model": return "T5 S3 Pro Lite"
        case "connection": return connectionText
        case "auth": return linked ? "Authorized" : (conn == .unauth ? "Not authorized" : "—")
        case "battery": return live("\(battery)%" + (charging ? ", charging" : ""))
        case "storage": return live(sd ? "\(sdFree.formatted()) GB free of \(sdTotal.formatted())" : "No card")
        case "firmware": return live(firmware)
        case "update": return self.live == true ? "Updates over USB" : !fresh || !hasTelemetry ? "Unknown" : (update ? "0.10 available" : "Up to date")
        case "lock": return !fresh || !hasTelemetry ? "Unknown" : (locked ? "Locked" : "Unlocked")
        case "lastSync": return !known ? "Never" : (syncing ? "Syncing…" : lastSync)
        case "lastError": return outcome == "failed" ? "Action rejected by device" : (outcome == "expired" ? "Request expired" : "None")
        case "wifi": return live("Managed on Pocket")
        case "timeSource": return "iPhone (Current Time)"
        case "docLimit": return "1 MB per file"
        case "display": return "4.7 in e-paper, 540 x 960"
        case "cpu": return "ESP32-S3, 8 MB PSRAM"
        case "radios": return "Wi-Fi, Bluetooth LE"
        case "none": return "Not built in"
        case "never": return "Never"
        case "lockedPolicy": return "Always hidden"
        case "appVersion": return "0.3"
        case "dataKind": return self.live == true ? "Live connection" : "Simulated"
        default:
            if bind.hasPrefix("perm.") { return allowed(String(bind.dropFirst(5))) ? "Allowed" : "Not allowed" }
            return "—"
        }
    }
}

enum Shared {
    static func data(_ name: String, in bundle: Bundle = .main) -> Data {
        guard let url = bundle.url(forResource: name, withExtension: "json"),
              let data = try? Data(contentsOf: url) else { fatalError("Missing bundled \(name).json") }
        return data
    }
    static func catalog(in bundle: Bundle = .main) -> Catalog {
        do { return try JSONDecoder().decode(Catalog.self, from: data("catalog", in: bundle)) }
        catch { fatalError("Bad catalog.json: \(error)") }
    }
}

/// Synthetic data built from scenarios.json.
struct MockDevice {
    let base: [String: Any]
    let scenarios: [Scenario]

    init(bundle: Bundle = .main) {
        let root = (try? JSONSerialization.jsonObject(with: Shared.data("scenarios", in: bundle))) as? [String: Any] ?? [:]
        base = root["base"] as? [String: Any] ?? [:]
        scenarios = (root["scenarios"] as? [[String: Any]] ?? []).compactMap { s in
            guard let id = s["id"] as? String, let title = s["title"] as? String,
                  let group = s["group"] as? String, let patch = s["patch"] as? [String: Any] else { return nil }
            return Scenario(id: id, title: title, group: group, patch: patch)
        }
    }

    func state(_ active: Set<String>) -> DeviceState {
        var merged = base
        for s in scenarios where active.contains(s.id) { merged.merge(s.patch) { _, new in new } }
        merged["telemetry"] = true
        guard let data = try? JSONSerialization.data(withJSONObject: merged),
              let state = try? JSONDecoder().decode(DeviceState.self, from: data) else { return DeviceState() }
        return state
    }
}
