import SwiftUI

struct CloseButton: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        Button { dismiss() } label: { Image(systemName: "xmark").font(.body.weight(.semibold)).frame(width: 44, height: 44) }
            .foregroundStyle(.white).accessibilityLabel("Close")
    }
}

// MARK: Pocket on screen

/// The demo screen state, kept apart from the view so it can be tested.
struct PlayState: Equatable {
    var screen = "home"
    var pins = 0
    var remote = false

    /// Returns a message when the tap is refused.
    mutating func tap(_ to: String) -> String? {
        if remote && screen == "lock" { return "Unlock it on Pocket" }
        if remote && PlayMap.shared.private.contains(to) { return "That one stays on Pocket" }
        guard screen == "lock" else { screen = to; pins = 0; return nil }
        switch to {
        case "unlock": if pins >= 6 { screen = "home"; pins = 0 }
        case "delete": pins = max(0, pins - 1)
        default: pins = min(12, pins + 1)
        }
        return nil
    }
    mutating func home() -> String? {
        if screen == "lock" { return remote ? "Unlock it on Pocket" : nil }
        screen = "home"
        return nil
    }
    mutating func lock() { screen = "lock"; pins = 0 }
}

/// One view: it controls Pocket when authorized, and is practice when not.
struct PlayView: View {
    @EnvironmentObject var model: AppModel
    @State private var play = PlayState()
    @State private var typing = false

    private var hint: String {
        if play.remote && play.screen == "private" { return "A private screen is open on Pocket. Home leaves it." }
        if play.remote { return play.screen == "lock" ? "Locked. Unlock it on Pocket." : "Tap to use Pocket. Drag to spin." }
        if play.screen == "lock" { return "Any 6 digits work here. Don't use your real PIN." }
        if model.state.linked { return "Practice. To use the real one, turn on Phone control on Pocket: Connectivity, then Bluetooth." }
        return model.state.conn == .unauth ? "Practice. Finish pairing to use the real one." : "Pocket isn't connected. Look around."
    }

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                if !play.remote { Text("Practice").font(.headline) }
                HStack { Spacer(); CloseButton() }
            }
            PocketModel(screen: play.screen, pins: play.pins, dimPrivate: play.remote, handsOn: true, onTap: tapped) { press("lock") }
                .padding(.horizontal, -16)
            Text(hint).font(.footnote).foregroundStyle(Color.quiet).multilineTextAlignment(.center).frame(minHeight: 36)
            HStack(spacing: 10) {
                key("house", "Home") { press("home") }
                key("chevron.up", "Up") { press("up") }
                key("keyboard", "Type") { if play.screen == "lock" { report(play.remote ? "Unlock it on Pocket" : "Unlock it first") } else { typing = true } }
                key("chevron.down", "Down") { press("down") }
                key("lock", "Lock") { press("lock") }
            }
            .padding(.bottom, 8)
        }
        .padding(.horizontal, 16)
        .background { EllipticalGradient(colors: [Color(white: 0.23), Color(white: 0.09), .black], center: .init(x: 0.5, y: 0.44), endRadiusFraction: 0.6).ignoresSafeArea() }
        .onAppear { start() }
        .onChange(of: controls) { start() }
        .onChange(of: model.state.screen) { if isReal { play.screen = model.state.screen ?? "off" } }
        .sheet(isPresented: $typing) {
            DraftSheet(draft: Draft(id: "type", title: "Type on Pocket", placeholder: "Text for the open field", button: "Send", done: "Typed"))
        }
    }

    private func start() {
        play = PlayState(remote: controls)
        if isReal { play.screen = model.state.screen ?? "off" }
        else if model.state.locked && model.demo { play.lock() }
    }
    private var controls: Bool { model.state.linked && model.state.control != false }
    /// On the real device the picture follows what Pocket reports, not what was tapped.
    private var isReal: Bool { controls && !model.demo }

    private func press(_ key: String) {
        if isReal {
            if play.screen == "lock" { return report("Unlock it on Pocket") }
            return model.send(.key, key)
        }
        switch key {
        case "home": report(play.home())
        case "lock": play.lock()
        default: scroll(key == "up" ? "Scrolled up" : "Scrolled down")
        }
    }
    private func open(_ name: String) {
        if isReal {
            var probe = play
            if let refusal = probe.tap(name) { return report(refusal) }
            return model.send(.open, name)
        }
        report(play.tap(name))
    }
    private func scroll(_ done: String) {
        if play.screen == "lock" { report(play.remote ? "Unlock it on Pocket" : "Unlock it first") }
        else if model.demo { model.finish(done) }
    }
    private func tapped(_ tap: PocketTap) {
        switch tap {
        case .screen(let p):
            if let spot = PlayMap.shared.screens[play.screen]?.first(where: { $0.contains(p) }) { open(spot.to) }
        case .homeKey: press("home")
        case .body: break
        }
    }
    private func report(_ refusal: String?) { if let refusal { model.toast = Toast(text: refusal, tone: "warn") } }

    private func key(_ icon: String, _ label: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Image(systemName: icon).font(.title3).frame(width: 60, height: 60).background(Color(white: 0.16), in: Circle()) }
            .foregroundStyle(.white).accessibilityLabel(label)
    }
}

// MARK: Control Center

struct ControlCenter: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var level = 0.45

    var body: some View {
        let off = model.state.controlBlock
        VStack {
            ZStack { Text("Control Center").font(.headline); HStack { Spacer(); CloseButton() } }
            Spacer()
            HStack(spacing: 26) {
                backlight.disabled(!off.isEmpty)
                VStack(spacing: 14) {
                    if model.demo { toggleKey("cc.quiet", "moon", "Quiet") }
                    key("lock", "Lock") { dismiss(); model.lockPocket() }
                    key("arrow.clockwise", "Refresh") { model.perform("refresh") }
                    if model.demo { toggleKey("cc.find", "waveform", "Find") }
                }
                .disabled(!off.isEmpty)
            }
            .opacity(off.isEmpty ? 1 : 0.4)
            key("candybarphone", "Screen") {
                dismiss()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { model.cover = .explore }
            }
            .padding(.top, 24)
            Spacer()
            Text(off).font(.footnote).foregroundStyle(Color.quiet)
        }
        .padding(.horizontal, 24).padding(.bottom, 24)
        .onAppear { level = model.state.light.map { Double($0) / 100 } ?? model.prefs["backlight"] as? Double ?? 0.45 }
    }

    private var backlight: some View {
        GeometryReader { g in
            ZStack(alignment: .bottom) {
                Rectangle().fill(.white.opacity(0.12))
                Rectangle().fill(.white).frame(height: g.size.height * level)
                Image(systemName: "sun.max").font(.title).foregroundStyle(level < 0.14 ? .white : .black).padding(.bottom, 24)
            }
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { level = min(1, max(0, 1 - $0.location.y / g.size.height)) }
                .onEnded { _ in model.setLight(level) })
        }
        .frame(width: 104, height: 306).clipShape(RoundedRectangle(cornerRadius: 34))
        .accessibilityElement().accessibilityLabel("Backlight").accessibilityValue(level.formatted(.percent.precision(.fractionLength(0))))
        .accessibilityAdjustableAction { level = min(1, max(0, level + ($0 == .increment ? 0.1 : -0.1))); model.setLight(level) }
    }
    private func toggleKey(_ pref: String, _ icon: String, _ title: String) -> some View {
        key(icon, title, on: model.flag(pref)) { model.set(pref, !model.flag(pref)) }
            .accessibilityAddTraits(model.flag(pref) ? .isSelected : [])
    }
    private func key(_ icon: String, _ title: String, on: Bool = false, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            HStack(spacing: 12) { Image(systemName: icon).frame(width: 26); Text(title).fontWeight(.semibold); Spacer(minLength: 0) }
                .padding(.horizontal, 18).frame(width: 168, height: 66)
                .foregroundStyle(on ? .black : .white).background(on ? Color.white : .white.opacity(0.12), in: Capsule())
        }
    }
}

// MARK: Pairing

struct PairView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var turn = false

    var body: some View {
        let done = model.state.conn == .connected
        let needsCode = !model.demo && model.state.conn == .unauth
        VStack(spacing: 14) {
            HStack { Spacer(); CloseButton() }
            Spacer()
            ZStack {
                Circle().stroke(done ? AnyShapeStyle(.white) : AnyShapeStyle(AngularGradient(colors: [.white, .clear, .clear, .white], center: .center)), lineWidth: 3)
                    .rotationEffect(.degrees(turn ? 360 : 0))
                    .animation(done ? .default : .linear(duration: 1.6).repeatForever(autoreverses: false), value: turn)
                PocketModel(screen: done ? "home" : "off").frame(width: 260, height: 260)
            }
            .frame(width: 320, height: 320)
            Text(done ? "Connected" : needsCode ? "Pair with a code" : "Looking for Pocket").font(.title2.weight(.semibold))
            Text(done ? (model.demo ? "Demo pairing" : "Your Pocket is ready.")
                 : needsCode ? "On Pocket, open Connectivity, then Bluetooth, and leave that screen open. Then tap Show code and check that both screens match."
                 : "Keep it on and nearby.")
                .font(.subheadline).foregroundStyle(Color.quiet).multilineTextAlignment(.center)
            if needsCode {
                Button("Show code") { model.finishPairing() }.buttonStyle(PrimaryStyle())
                Text("No code? In iOS Settings, open Bluetooth, tap the i next to PocketOS, choose Forget This Device, then come back here.")
                    .font(.footnote).foregroundStyle(Color.quiet).multilineTextAlignment(.center)
            }
            Spacer()
        }
        .padding(.horizontal, 24)
        .onAppear { turn = true }
        .task(id: done) {
            guard done else { return }
            try? await Task.sleep(for: .seconds(1.6))
            if !Task.isCancelled { dismiss() }
        }
    }
}

struct DraftSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let draft: Draft
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(draft.title).font(.title3.weight(.semibold))
            TextField(draft.placeholder, text: $text, axis: .vertical).lineLimit(4...8).focused($focused)
                .padding(14).background(Color.card, in: RoundedRectangle(cornerRadius: 16))
                .onChange(of: text) { _, new in if new.count > 1000 { text = String(new.prefix(1000)) } }
            Button(draft.button) { dismiss(); model.submit(draft, text) }.buttonStyle(PrimaryStyle())
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel") { dismiss() }.buttonStyle(PrimaryStyle(soft: true))
        }
        .padding(22)
        .presentationDetents([.medium, .large]).presentationBackground(Color.block)
        .onAppear { focused = true }
    }
}
