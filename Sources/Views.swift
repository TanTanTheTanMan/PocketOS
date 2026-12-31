import SwiftUI

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @AppStorage("startTab") private var startTab = "device"  // launch argument for CI screenshots
    @AppStorage("startCover") private var startCover = ""
    @State private var tab = "device"

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack { HomeView(tab: $tab) }.tabItem { Label("Pocket", systemImage: "candybarphone") }.tag("device")
            NavigationStack { SyncView() }.tabItem { Label("Sync", systemImage: "arrow.triangle.2.circlepath") }.tag("sync")
            NavigationStack { ActionsView() }.tabItem { Label("Actions", systemImage: "bolt") }.tag("actions")
            NavigationStack { SettingsView() }.tabItem { Label("Settings", systemImage: "gearshape") }.tag("settings")
        }
        .tint(.white)
        .fullScreenCover(item: $model.cover) { cover in
            Group {
                switch cover {
                case .control: ControlCenter().presentationBackground(.ultraThinMaterial)
                case .pair: PairView().presentationBackground(.black)
                case .explore: PlayView().presentationBackground(.black)
                }
            }
            .modifier(ToastLayer())
        }
        .sheet(item: $model.draft) { DraftSheet(draft: $0) }
        .sheet(isPresented: $model.slackSheet) { SlackSheet() }
        .sheet(isPresented: $model.keysSheet) { KeysSheet() }
        .sheet(isPresented: $model.updateSheet) { UpdateSheet(updater: model.updater) }
        .modifier(ToastLayer())
        .onAppear { tab = startTab; if model.demo { model.cover = Cover(rawValue: startCover) } else { CoverArt.askForMusic() } }
    }
}

struct ToastLayer: ViewModifier {
    @EnvironmentObject var model: AppModel
    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            if let t = model.toast {
                HStack(spacing: 10) { Dot(tone: t.tone); Text(t.text).font(.subheadline.weight(.medium)) }
                    .padding(.horizontal, 20).padding(.vertical, 13)
                    .background(Color(white: 0.17), in: Capsule())
                    .padding(.top, 4)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task(id: t) {
                        UIAccessibility.post(notification: .announcement, argument: t.text)
                        try? await Task.sleep(for: .seconds(2.6))
                        if !Task.isCancelled { model.toast = nil }
                    }
            }
        }
        .animation(.snappy, value: model.toast)
    }
}

// MARK: Home

struct HomeView: View {
    @EnvironmentObject var model: AppModel
    @Binding var tab: String

    private var warnings: [(String, String)] {
        let s = model.state
        if s.telemetry == false {
            return []
        }
        var w: [(String, String)] = []
        if s.conn == .unauth { w.append(("Finish authorizing Pocket to use it here.", "bad")) }
        if s.stale { w.append(("Showing older information.", "warn")) }
        if s.battery <= 15 && !s.charging { w.append(("Battery is low. Charge Pocket soon.", "bad")) }
        if s.sd && s.sdFree < 1 { w.append(("The memory card is almost full.", "warn")) }
        if s.update && s.fresh { w.append(("A firmware update is available.", "warn")) }
        if !s.allowed("ancs") { w.append(("Pocket can't see your alerts. Open Sync, then Notifications.", "warn")) }
        return w
    }

    var body: some View {
        let s = model.state
        ScrollView {
            VStack(spacing: 10) {
                hero(s)
                if s.known {
                    ForEach(warnings, id: \.0) { AlertRow(text: $0.0, tone: $0.1) }
                    if s.live == true, s.conn == .unauth {
                        AlertRow(text: "Alerts and time work. Pair with a code to use everything else.", tone: "warn")
                        Button("Finish pairing") { model.cover = .pair }.buttonStyle(PrimaryStyle())
                    }
                    SectionTitle(text: "Send to Pocket")
                    quickCards(s)
                    SectionTitle(text: "Stats")
                    StatsGrid()
                } else {
                    Text("Meet your Pocket").font(.title2.weight(.semibold))
                    Text("Turn it on and hold it near your iPhone.").font(.subheadline).foregroundStyle(Color.quiet)
                    Button("Connect Pocket") { model.perform("pair") }.buttonStyle(PrimaryStyle()).padding(.top, 12)
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .background(Color.black)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                NavigationLink { PageView(page: model.catalog.settings.first { $0.id == "pairing" }!) } label: { Image(systemName: "link") }
                    .accessibilityLabel("Pairing")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { model.cover = .control } label: { Image(systemName: "slider.horizontal.3") }
                    .accessibilityLabel("Control Center").disabled(!s.known)
            }
        }
        .task {
            while !Task.isCancelled {
                model.readSignal()
                model.syncWeather()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func hero(_ s: DeviceState) -> some View {
        VStack(spacing: 8) {
            PocketModel(screen: !s.known ? "off" : s.locked ? "lock" : "home", dimmed: !s.linked && !(s.telemetry == false && s.conn == .unauth)) { _ in
                if s.known { model.cover = .explore }
            }
            .frame(height: 344).padding(.horizontal, -20)
            if s.known {
                NavigationLink { HardwareView() } label: { Text(s.name).font(.title.weight(.semibold)) }.buttonStyle(.plain)
                StatusPill(text: s.connectionText + (s.linked && s.locked ? " · Locked" : ""), tone: s.connectionTone)
            }
        }
        .background(alignment: .top) {
            EllipticalGradient(colors: [Color(white: 0.23), Color(white: 0.11), .black], center: .center, endRadiusFraction: 0.5)
                .frame(height: 620).padding(.horizontal, -70).offset(y: -140)
        }
    }

    private func quickCards(_ s: DeviceState) -> some View {
        let off = s.blockReason("link")
        let cards: [(icon: String, title: String, sub: String, cta: String, action: String, ok: Bool)] = [
            ("square.and.pencil", "Note", "Jot it down", "Write", "sendNote", true),
            ("doc", "Document", s.live == true ? "Not available yet" : s.sd ? "For the reader" : "No memory card", "Choose", "sendDocument", s.sd && s.live != true),
            ("link", "Link", "Save for later", "Paste", "sendLink", true),
        ]
        return ScrollView(.horizontal) {
            HStack(spacing: 10) {
                ForEach(cards, id: \.title) { c in
                    HStack(spacing: 14) {
                        Swatch(icon: c.icon, active: off.isEmpty)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c.title).font(.body.weight(.semibold))
                            Text(off.isEmpty ? c.sub : off.replacingOccurrences(of: "Pocket is n", with: "N"))
                                .font(.footnote).foregroundStyle(Color.quiet).lineLimit(1).minimumScaleFactor(0.8)
                        }
                        Spacer(minLength: 0)
                        Button(c.cta) { model.perform(c.action) }.buttonStyle(PillStyle()).disabled(!off.isEmpty || !c.ok).padding(.trailing, 14)
                    }
                    .background(Color.block).clipShape(RoundedRectangle(cornerRadius: 14))
                    .containerRelativeFrame(.horizontal) { width, _ in width * 0.88 }
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned).scrollIndicators(.hidden)
        .contentMargins(.horizontal, 20, for: .scrollContent)
        .padding(.horizontal, -20)
    }
}

struct StatsGrid: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        let s = model.state, known = s.hasTelemetry, off = s.blockReason("link")
        let low = known && s.battery <= 15 && !s.charging
        let used = s.sd && s.sdTotal > 0 ? 1 - s.sdFree / s.sdTotal : 0
        Grid(horizontalSpacing: 10, verticalSpacing: 10) {
            GridRow {
                stat("Battery", known ? "\(s.battery)" : "—", known ? "%" : "", known ? Double(s.battery) / 100 : 0, low ? .red : .white,
                     !known ? "Not reported yet" : s.charging ? "Charging" : low ? "Charge soon" : "On battery")
                stat("Storage", known && s.sd ? s.sdFree.formatted() : "—", known && s.sd ? "GB free" : "", known ? used : 0, used > 0.95 ? .orange : .white,
                     !known ? "Not reported yet" : s.sd ? "of \(s.sdTotal.formatted()) GB" : "No memory card")
            }
            GridRow {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Last sync").font(.subheadline.weight(.medium))
                            Text(s.value("lastSync")).font(.system(size: 28, weight: .light)).lineLimit(1).minimumScaleFactor(0.6)
                        }
                        Spacer()
                        Button(s.syncing ? "Syncing" : "Sync") { model.perform("syncNow") }.buttonStyle(PillStyle(solid: true)).disabled(!off.isEmpty || s.syncing)
                    }
                    if !off.isEmpty { Text(off).font(.footnote).foregroundStyle(Color.quiet) }
                }
                .outlined().gridCellColumns(2)
            }
            GridRow {
                VStack(alignment: .leading) {
                    Text("Signal").font(.subheadline.weight(.medium))
                    SignalGauge(rssi: s.conn == .connected || s.conn == .unauth ? s.rssi : nil)
                }
                .outlined()
                VStack(alignment: .leading, spacing: 4) {
                    Text("Firmware").font(.subheadline.weight(.medium))
                    BigNumber(value: known ? String(s.firmware.prefix { $0 != " " }) : "—")
                    Spacer(minLength: 0)
                    Text(known ? s.value("update") : "Not reported yet").font(.footnote).foregroundStyle(Color.quiet)
                }
                .frame(maxHeight: .infinity, alignment: .top).outlined()
            }
        }
        .opacity(known && !s.fresh ? 0.6 : 1)
    }

    private func stat(_ title: String, _ value: String, _ unit: String, _ level: Double, _ tint: Color, _ caption: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline.weight(.medium))
            BigNumber(value: value, unit: unit)
            Meter(value: level, tint: tint)
            Text(caption).font(.footnote).foregroundStyle(Color.quiet)
        }
        .outlined().accessibilityElement(children: .combine)
    }
}

// MARK: Sync, actions, settings

struct SyncView: View {
    @EnvironmentObject var model: AppModel
    @AppStorage("startPage") private var startPage = ""  // launch argument for CI screenshots
    @State private var opened: Page?

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                ForEach(model.catalog.integrations) { page in
                    let status = model.status(page), row = model.mainToggle(page)
                    let blocked = row?.needs.map { !model.state.allowed($0) } ?? false
                    HStack(spacing: 0) {
                        NavigationLink { PageView(page: page) } label: {
                            HStack(spacing: 14) {
                                Swatch(icon: page.icon ?? "doc", active: !status.tone.isEmpty || row == nil)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(page.title).font(.body.weight(.semibold))
                                    Text(status.text).font(.footnote).foregroundStyle(Color.quiet).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if let row, !blocked, !model.state.isInert(page.id) {
                            Toggle("", isOn: model.toggle(row)).toggleStyle(MonoToggle()).frame(width: 64)
                                .disabled(model.state.isUnsupported(page.id)).accessibilityLabel(page.title)
                        } else if blocked, row?.needs == "ancs" {
                            NavigationLink("Allow") { PageView(page: page) }.buttonStyle(PillStyle())
                        } else if blocked {
                            Button("Allow") { model.allow(row?.needs) }.buttonStyle(PillStyle())
                        } else {
                            NavigationLink("Open") { PageView(page: page) }.buttonStyle(PillStyle())
                        }
                    }
                    .padding(.trailing, 14)
                    .background(Color.block).clipShape(RoundedRectangle(cornerRadius: 14))
                }
            }
            .padding(20)
        }
        .background(Color.black)
        .navigationTitle("Sync").navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: Binding(get: { opened != nil }, set: { if !$0 { opened = nil } })) {
            if let opened { PageView(page: opened) }
        }
        .onAppear { if !startPage.isEmpty { opened = (model.catalog.apps + model.catalog.integrations).first { $0.id == startPage } } }
    }
}

struct ActionsView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        let why = model.state.blockReason("link")
        ScrollView {
            VStack(spacing: 12) {
                Player()
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
                    ForEach(model.catalog.actions.filter { !["nowPlaying", "playPause"].contains($0.id) }) { a in
                        let off = a.id == "refresh" ? model.state.controlBlock : model.state.blockReason("link", item: a.id)
                        Button { model.perform(a.id) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Image(systemName: a.icon).font(.callout).foregroundStyle(off.isEmpty ? .white : Color.faint)
                                    .frame(width: 38, height: 38).background(off.isEmpty ? Color.swatch : Color(white: 0.14), in: Circle())
                                Spacer(minLength: 20)
                                Text(a.title).font(.body.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                                Text(why.isEmpty && !off.isEmpty ? off : a.confirm == "iphone" ? "Asks first" : "Instant").font(.footnote).foregroundStyle(Color.quiet)
                            }
                            .outlined()
                        }
                        .buttonStyle(.plain).disabled(!off.isEmpty)
                    }
                }
                if !why.isEmpty { AlertRow(text: why, tone: "") }
            }
            .padding(20)
        }
        .background(Color.black)
        .navigationTitle("Actions").navigationBarTitleDisplayMode(.inline)
    }
}

struct Player: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        let why = model.state.blockReason("link", item: "nowPlaying"), on = why.isEmpty
        VStack(spacing: 14) {
            HStack(spacing: 16) {
                RoundedRectangle(cornerRadius: 12).fill(on
                    ? AnyShapeStyle(AngularGradient(colors: [.white, .gray, Color(white: 0.12), Color(white: 0.66), .white], center: UnitPoint(x: 0.6, y: 0.4)))
                    : AnyShapeStyle(Color.swatch)).frame(width: 74, height: 74).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(on ? "Sample Track" : "Not playing").font(.headline)
                    Text(on ? "Demo Artist" : why).font(.footnote).foregroundStyle(Color.quiet)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 34) {
                ForEach([("backward.end.fill", "Previous"), ("play.fill", "Play or pause"), ("forward.end.fill", "Next")], id: \.1) { icon, label in
                    Button { model.perform("media") } label: { Image(systemName: icon).font(.title2).frame(width: 48, height: 48) }
                        .accessibilityLabel(label)
                }
            }
            .foregroundStyle(on ? .white : Color.faint).disabled(!on)
        }
        .padding(18)
        .background(LinearGradient(colors: [Color(white: 0.2), Color(white: 0.09)], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 20))
    }
}

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    private let groups = [["pairing", "connectivity", "privacy", "security"], ["home", "display", "power", "firmware"], ["diagnostics", "reset", "about"]]

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                NavigationLink { HardwareView() } label: {
                    HStack(spacing: 14) {
                        Swatch(icon: "candybarphone")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.state.known ? model.state.name : "No Pocket").font(.body.weight(.semibold))
                            Text(model.state.connectionText).font(.footnote).foregroundStyle(Color.quiet)
                        }
                        Spacer()
                    }
                    .background(Color.block).clipShape(RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(.plain)
                ForEach(groups, id: \.self) { ids in
                    card(ids.compactMap { id in model.catalog.settings.first { $0.id == id } }) { page in
                        NavigationLink { PageView(page: page) } label: { navRow(page.icon ?? "gearshape", page.title) }.buttonStyle(.plain)
                    }
                }
                VStack(spacing: 0) {
                    Toggle(isOn: $model.demo) { Text("Demo mode") }.toggleStyle(MonoToggle()).padding(.horizontal, 16).frame(minHeight: 54)
                    if model.demo {
                        Divider().overlay(Color.hairline)
                        NavigationLink { ScenarioList() } label: { navRow("theatermasks", "Scenarios") }.buttonStyle(.plain)
                    }
                }
                .outlined(0)
            }
            .padding(20)
        }
        .background(Color.black)
        .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
    }

    private func card<Content: View>(_ pages: [Page], @ViewBuilder row: @escaping (Page) -> Content) -> some View {
        VStack(spacing: 0) {
            ForEach(pages) { page in
                if page.id != pages.first?.id { Divider().overlay(Color.hairline).padding(.leading, 56) }
                row(page)
            }
        }
        .outlined(0)
    }
    private func navRow(_ icon: String, _ title: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).frame(width: 26).accessibilityHidden(true)
            Text(title)
            Spacer()
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.faint).accessibilityHidden(true)
        }
        .padding(.horizontal, 16).frame(minHeight: 54).contentShape(Rectangle())
    }
}

struct ScenarioList: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        List(model.mock.scenarios) { s in
            Button { model.toggleScenario(s) } label: {
                LabeledContent(s.title) { if model.active.contains(s.id) { Image(systemName: "checkmark") } }
            }
        }
        .navigationTitle("Scenarios")
    }
}

// MARK: Detail pages

struct HardwareView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        let s = model.state
        PageBody(sections: model.catalog.hardware.sections, pageID: "hardware") {
            PocketModel(screen: !s.known ? "off" : s.locked ? "lock" : "home") { _ in if s.known { model.cover = .explore } }.frame(height: 280)
            Text(s.known ? s.name : "No Pocket").font(.title2.weight(.semibold))
        }
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Renders any page defined in catalog.json.
struct PageView: View {
    @EnvironmentObject var model: AppModel
    let page: Page
    var body: some View {
        let isSettings = page.status == nil
        PageBody(sections: page.sections, pageID: page.id) {
            if !isSettings {
                Lead(icon: page.icon ?? "doc", title: page.title, text: page.summary ?? "")
                if let sample = page.sample {
                    PaperAlert(app: page, sample: sample)
                } else {
                    let status = model.status(page)
                    StatusPill(text: status.text, tone: status.tone).padding(.top, 6)
                }
                if let p = page.permission, !model.state.allowed(p) {
                    if p == "ancs" {
                        // iOS keeps this switch with the Bluetooth device, and apps cannot link to it.
                        AlertRow(text: "In iOS Settings, open Bluetooth, tap the i next to PocketOS, then turn on Share System Notifications.", tone: "warn").padding(.top, 6)
                    } else {
                        Button("Allow access") { model.allow(p) }.buttonStyle(PrimaryStyle()).padding(.top, 6)
                    }
                }
            }
        }
        .navigationTitle(isSettings ? page.title : "").navigationBarTitleDisplayMode(.inline)
    }
}

/// How an alert reads on Pocket. Same format as core/connectivity/ancs.cpp.
struct PaperAlert: View {
    @EnvironmentObject var model: AppModel
    let app: Page
    let sample: Sample
    var body: some View {
        let rows = app.sections[0].rows
        let on = model.toggle(rows[0]).wrappedValue && model.state.allowed("ancs"), level = model.choice(rows[1]).wrappedValue
        let title = on && level != "App name only" ? "\(app.title): \(sample.title)" : app.title
        let full = [sample.subtitle, sample.body].filter { !$0.isEmpty }.joined(separator: " - ")
        VStack(alignment: .leading, spacing: 4) {
            Text("PHONE  /  \(title)").font(.subheadline.weight(.semibold)).foregroundStyle(Color(white: 0.09))
            Text(!on ? "Alerts are off" : level == "Full" ? full : level == "Sender only" ? "New alert" : "1 new alert")
                .font(.footnote).foregroundStyle(Color(white: 0.33))
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(16)
        .overlay(Rectangle().stroke(Color(white: 0.09)).padding(5))
        .background(Color(white: 0.86), in: RoundedRectangle(cornerRadius: 4))
        .opacity(on ? 1 : 0.4).padding(.top, 12)
        .accessibilityElement(children: .combine)
    }
}

struct PageBody<Header: View>: View {
    @EnvironmentObject var model: AppModel
    let sections: [SectionDef]
    let pageID: String
    @ViewBuilder var header: Header
    @State private var confirming: Row?

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                header
                if model.state.isInert(pageID) { AlertRow(text: "These options can't change Pocket yet.", tone: "") }
                ForEach(sections.indices, id: \.self) { i in
                    SectionTitle(text: sections[i].header)
                    VStack(spacing: 0) {
                        ForEach(sections[i].rows.indices, id: \.self) { j in
                            if j > 0 { Divider().overlay(Color.hairline).padding(.leading, 16) }
                            row(sections[i].rows[j]).padding(.horizontal, 16).padding(.vertical, 8).frame(minHeight: 54)
                        }
                    }
                    .outlined(0)
                    if let f = sections[i].footer {
                        Text(f).font(.footnote).foregroundStyle(Color.quiet).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 24)
        }
        .background(Color.black)
        .confirmationDialog(confirming?.confirm ?? "", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }), titleVisibility: .visible) {
            Button(confirming?.label ?? "", role: .destructive) { model.perform(confirming?.action ?? "") }
        }
    }

    @ViewBuilder private func row(_ row: Row) -> some View {
        switch row.t {
        case "value":
            HStack { Text(row.label); Spacer(); Text(model.state.value(row.bind ?? "")).foregroundStyle(Color.quiet).multilineTextAlignment(.trailing) }
                .accessibilityElement(children: .combine)
        case "toggle":
            Toggle(row.label, isOn: model.toggle(row)).toggleStyle(MonoToggle())
                .disabled(model.state.isInert(pageID) || model.state.isUnsupported(pageID) || (row.needs.map { !model.state.allowed($0) } ?? false))
        case "choice":
            HStack {
                Text(row.label)
                Spacer()
                Picker(row.label, selection: model.choice(row)) { ForEach(row.options ?? [], id: \.self) { Text($0).tag($0) } }
                    .labelsHidden().tint(Color.quiet).disabled(model.state.isInert(pageID))
            }
        case "link":
            if let app = model.catalog.apps.first(where: { "app:\($0.id)" == row.to }) {
                NavigationLink { PageView(page: app) } label: {
                    HStack(spacing: 14) {
                        Image(systemName: app.icon ?? "app").frame(width: 26)
                        Text(row.label)
                        Spacer()
                        Text(model.toggle(row).wrappedValue ? "On" : "Off").foregroundStyle(Color.quiet)
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.faint)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        default:
            let why = model.state.blockReason(row.needs ?? "link", item: pageID)
            Button { if row.confirm != nil { confirming = row } else { model.perform(row.action ?? "") } } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.label).fontWeight(.semibold).foregroundStyle(!why.isEmpty ? Color.faint : row.destructive == true ? .red : .white)
                    if !why.isEmpty { Text(why).font(.footnote).foregroundStyle(Color.quiet) }
                }
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(!why.isEmpty)
        }
    }
}
