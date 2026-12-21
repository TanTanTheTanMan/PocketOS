import SwiftUI

func toneColor(_ tone: String) -> Color {
    switch tone {
    case "ok": return .green
    case "warn": return .orange
    case "bad": return .red
    default: return .secondary
    }
}

struct StatusLine: View {
    let text: String
    let tone: String
    var body: some View {
        Label { Text(text) } icon: { Circle().fill(toneColor(tone)).frame(width: 8, height: 8) }
    }
}

struct RootView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        TabView {
            NavigationStack { DeviceView() }.tabItem { Label("Device", systemImage: "ipad.gen2") }
            NavigationStack { SyncView() }.tabItem { Label("Sync", systemImage: "arrow.triangle.2.circlepath") }
            NavigationStack { ActionsView() }.tabItem { Label("Actions", systemImage: "bolt") }
            NavigationStack { SettingsView() }.tabItem { Label("Settings", systemImage: "gearshape") }
        }
        .alert(model.message ?? "", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK", role: .cancel) {}
        }
        .safeAreaInset(edge: .top) {
            if model.demo { Text("Demo data").font(.caption).foregroundStyle(.orange) }
        }
    }
}

struct DeviceView: View {
    @EnvironmentObject var model: AppModel

    private var warnings: [(String, String)] {
        let s = model.state
        var w: [(String, String)] = []
        if s.conn == .unauth { w.append(("Pocket is paired but not authorized. No commands or data are sent.", "bad")) }
        if !s.hasTelemetry { return w }
        if s.stale { w.append(("Device information is out of date.", "warn")) }
        if s.battery <= 15 && !s.charging { w.append(("Battery is low (\(s.battery)%).", "bad")) }
        if !s.sd { w.append(("No microSD card. Document transfer is unavailable.", "warn")) }
        else if s.sdFree < 1 { w.append(("microSD card is nearly full.", "warn")) }
        if s.update && s.fresh { w.append(("A firmware update is available.", "warn")) }
        return w
    }

    var body: some View {
        let s = model.state
        List {
            Section {
                VStack(spacing: 8) {
                    DeviceArt(locked: s.locked && s.linked, known: s.known)
                    Text(s.known ? s.name : "No Pocket paired").font(.title2.bold())
                    StatusLine(text: s.connectionText, tone: s.linked ? (s.stale ? "warn" : "ok") : "")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                if s.known {
                    NavigationLink("Hardware details") { PageView(page: model.catalog.hardware) }
                } else {
                    Button("Pair a device") { model.perform("pair") }
                }
            }
            if !warnings.isEmpty {
                Section { ForEach(warnings, id: \.0) { StatusLine(text: $0.0, tone: $0.1).font(.subheadline) } }
            }
            if s.known {
                Section {
                    LabeledContent("Battery", value: s.value("battery"))
                    LabeledContent("microSD", value: s.value("storage"))
                    LabeledContent("Firmware", value: s.value("firmware"))
                    LabeledContent("Last sync", value: s.value("lastSync"))
                } footer: {
                    Text(s.hasTelemetry ? "" : "This Pocket firmware does not report these yet.")
                }
                Section {
                    Button("Sync now") { model.perform("syncNow") }
                    Button("Send to Pocket") { model.perform("sendNote") }
                } footer: { Text(s.blockReason("link")) }
                .disabled(!s.blockReason("link").isEmpty)
                Section("Integrations") {
                    ForEach(model.catalog.integrations.filter { !model.status($0).tone.isEmpty }) { page in
                        NavigationLink { PageView(page: page) } label: {
                            LabeledContent(page.title, value: model.status(page).text)
                        }
                    }
                }
            }
        }
        .navigationTitle("PocketLink")
    }
}

struct DeviceArt: View {
    let locked: Bool
    let known: Bool
    var body: some View {
        RoundedRectangle(cornerRadius: 9).fill(Color(white: 0.12)).frame(width: 92, height: 150)
            .overlay(alignment: .top) {
                ZStack {
                    Rectangle().fill(known ? Color(white: 0.87) : Color(white: 0.42))
                    if locked {
                        Image(systemName: "lock").foregroundStyle(.black)
                    } else if known {
                        Image(systemName: "square.grid.3x3").font(.system(size: 44, weight: .ultraLight)).foregroundStyle(.black)
                    }
                }
                .frame(width: 76, height: 122).padding(.top, 9)
            }
            .overlay(alignment: .bottom) { Circle().stroke(.gray).frame(width: 8, height: 8).padding(.bottom, 5) }
            .accessibilityLabel("PocketOS device")
    }
}

struct SyncView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        List {
            Section {
                ForEach(model.catalog.integrations) { page in
                    NavigationLink { PageView(page: page) } label: {
                        Label {
                            VStack(alignment: .leading) {
                                Text(page.title)
                                Text(model.status(page).text).font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: page.icon ?? "doc") }
                    }
                }
            } footer: {
                Text("Only Time and Notifications work on real hardware today. The rest need firmware.")
            }
        }
        .navigationTitle("Sync")
    }
}

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        List {
            Section {
                ForEach(model.catalog.settings) { page in
                    NavigationLink { PageView(page: page) } label: { Label(page.title, systemImage: page.icon ?? "gearshape") }
                }
            }
            Section("Development") {
                Toggle("Demo data", isOn: $model.demo)
                if model.demo {
                    NavigationLink("Scenarios") { ScenarioList() }
                }
            }
        }
        .navigationTitle("Settings")
    }
}

struct ScenarioList: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        List(model.mock.scenarios) { s in
            Button { model.toggleScenario(s) } label: {
                LabeledContent(s.title, value: model.active.contains(s.id) ? "On" : "")
            }
        }
        .navigationTitle("Scenarios")
    }
}

/// Renders any page defined in catalog.json.
struct PageView: View {
    @EnvironmentObject var model: AppModel
    let page: Page
    @State private var confirming: Row?

    private var isConfirming: Binding<Bool> {
        Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } })
    }

    var body: some View {
        List {
            if page.status != nil {
                Section { StatusLine(text: model.status(page).text, tone: model.status(page).tone) }
            }
            ForEach(page.sections.indices, id: \.self) { i in
                Section {
                    ForEach(page.sections[i].rows.indices, id: \.self) { j in row(page.sections[i].rows[j]) }
                } header: {
                    Text(page.sections[i].header)
                } footer: {
                    Text(page.sections[i].footer ?? "")
                }
            }
            if let status = page.status {
                Section { EmptyView() } footer: { Text(model.catalog.status[status] ?? "") }
            }
        }
        .navigationTitle(page.title)
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(confirming?.confirm ?? "", isPresented: isConfirming, titleVisibility: .visible) {
            Button(confirming?.label ?? "", role: .destructive) { model.perform(confirming?.action ?? "") }
        }
    }

    @ViewBuilder private func row(_ row: Row) -> some View {
        switch row.t {
        case "value":
            LabeledContent(row.label, value: model.state.value(row.bind ?? ""))
        case "toggle":
            Toggle(row.label, isOn: model.toggle(row))
                .disabled(model.state.isUnsupported(page.id) || (row.needs.map { !model.state.allowed($0) } ?? false))
        case "choice":
            Picker(row.label, selection: model.choice(row)) {
                ForEach(row.options ?? [], id: \.self) { Text($0).tag($0) }
            }
        default:
            actionRow(row)
        }
    }

    private func actionRow(_ row: Row) -> some View {
        let why = model.state.blockReason(row.needs ?? "link", item: page.id)
        return Button(role: row.destructive == true ? .destructive : nil) {
            if row.confirm != nil { confirming = row } else { model.perform(row.action ?? "") }
        } label: {
            VStack(alignment: .leading) {
                Text(row.label)
                if !why.isEmpty { Text(why).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .disabled(!why.isEmpty)
    }
}

struct ActionsView: View {
    @EnvironmentObject var model: AppModel
    private let columns = [GridItem(.flexible()), GridItem(.flexible())]
    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(model.catalog.actions) { action in
                    NavigationLink { ActionView(action: action) } label: { ActionTile(action: action) }
                        .buttonStyle(.plain)
                }
            }
            .padding()
        }
        .navigationTitle("Actions")
    }
}

struct ActionTile: View {
    @EnvironmentObject var model: AppModel
    let action: ActionItem
    var body: some View {
        let enabled = model.state.blockReason("link", item: action.id).isEmpty
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: action.icon).font(.title2).foregroundStyle(enabled ? Color.accentColor : Color.secondary)
            Spacer(minLength: 0)
            Text(action.title).font(.subheadline.weight(.semibold))
            Text(action.confirm == "iphone" ? "Confirm on iPhone" : "Runs immediately")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 90, alignment: .leading)
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }
}

struct ActionView: View {
    @EnvironmentObject var model: AppModel
    let action: ActionItem
    var body: some View {
        let why = model.state.blockReason("link", item: action.id)
        List {
            Section {
                Button(action.confirm == "iphone" ? "Continue" : action.title) { model.perform(action.id) }
                    .disabled(!why.isEmpty)
            } footer: {
                Text([why, action.note, model.catalog.status[action.status] ?? ""].filter { !$0.isEmpty }.joined(separator: "\n\n"))
            }
        }
        .navigationTitle(action.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
