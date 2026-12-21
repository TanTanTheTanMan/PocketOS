import SwiftUI

struct CloseButton: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        Button { dismiss() } label: { Image(systemName: "xmark").font(.body.weight(.semibold)).frame(width: 44, height: 44) }
            .foregroundStyle(.white).accessibilityLabel("Close")
    }
}

// MARK: Explore and Remote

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

struct PlayView: View {
    @EnvironmentObject var model: AppModel
    @State private var play: PlayState
    @State private var typing = false

    init(remote: Bool) { _play = State(initialValue: PlayState(remote: remote)) }

    /// Remote is a demo until the firmware has an authorized channel.
    private var remoteBlock: String { model.demo ? (model.state.linked ? "" : "Pocket is not connected") : "Remote needs a Pocket update" }
    private var hint: String {
        if play.remote { return !remoteBlock.isEmpty ? remoteBlock : play.screen == "lock" ? "Locked. Unlock it on Pocket." : "Tap to open on Pocket." }
        return play.screen == "lock" ? "Demo. Any 6 digits unlock it, so don't use your real PIN." : "Tap the screen. Drag to spin. Hold the Home key to lock."
    }

    var body: some View {
        let usable = !play.remote || remoteBlock.isEmpty
        VStack(spacing: 8) {
            ZStack {
                HStack(spacing: 0) { segment("Explore", false); segment("Remote", true) }.padding(3).background(Color(white: 0.16), in: Capsule())
                HStack { Spacer(); CloseButton() }
            }
            PocketModel(screen: play.screen, pins: play.pins, dimPrivate: play.remote, dimmed: !usable, handsOn: true, onTap: tapped) {
                if usable { play.lock() }
            }
            .padding(.horizontal, -16)
            Text(hint).font(.footnote).foregroundStyle(Color.quiet).multilineTextAlignment(.center).frame(minHeight: 36)
            if play.remote {
                HStack(spacing: 10) {
                    key("house", "Home") { report(play.home()) }
                    key("chevron.up", "Up") { model.finish("Scrolled up") }
                    key("keyboard", "Type") { typing = true }
                    key("chevron.down", "Down") { model.finish("Scrolled down") }
                    key("lock", "Lock") { play.lock() }
                }
                .disabled(!usable).opacity(usable ? 1 : 0.4).padding(.bottom, 8)
            }
        }
        .padding(.horizontal, 16)
        .background { EllipticalGradient(colors: [Color(white: 0.23), Color(white: 0.09), .black], center: .init(x: 0.5, y: 0.44), endRadiusFraction: 0.6).ignoresSafeArea() }
        .onAppear { if model.state.locked { play.lock() } }
        .sheet(isPresented: $typing) {
            DraftSheet(draft: Draft(id: "type", title: "Type on Pocket", placeholder: "Text for the open field", button: "Send", done: "Typed"))
        }
        .animation(.snappy, value: play.remote)
    }

    private func tapped(_ tap: PocketTap) {
        guard !play.remote || remoteBlock.isEmpty else { return report(remoteBlock) }
        switch tap {
        case .screen(let p):
            if let spot = PlayMap.shared.screens[play.screen]?.first(where: { $0.contains(p) }) { report(play.tap(spot.to)) }
        case .homeKey: report(play.home())
        case .body: break
        }
    }
    private func report(_ refusal: String?) { if let refusal { model.toast = Toast(text: refusal, tone: "warn") } }

    private func segment(_ title: String, _ remote: Bool) -> some View {
        Button(title) { play = PlayState(remote: remote); if model.state.locked { play.lock() } }
            .font(.footnote.weight(.semibold)).padding(.horizontal, 18).frame(height: 34)
            .foregroundStyle(play.remote == remote ? .black : Color(white: 0.74))
            .background(play.remote == remote ? Color.white : .clear, in: Capsule())
            .accessibilityAddTraits(play.remote == remote ? .isSelected : [])
    }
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
        let off = model.state.blockReason("link")
        VStack {
            ZStack { Text("Control Center").font(.headline); HStack { Spacer(); CloseButton() } }
            Spacer()
            HStack(spacing: 26) {
                backlight.disabled(!off.isEmpty)
                VStack(spacing: 14) {
                    toggleKey("cc.quiet", "moon", "Quiet")
                    key("lock", "Lock") { dismiss(); model.lockPocket() }
                    key("arrow.clockwise", "Refresh") { model.perform("refresh") }
                    toggleKey("cc.find", "waveform", "Find")
                }
                .disabled(!off.isEmpty)
            }
            .opacity(off.isEmpty ? 1 : 0.4)
            key("candybarphone", "Remote") {
                dismiss()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { model.cover = .remote }
            }
            .padding(.top, 24)
            Spacer()
            Text(off).font(.footnote).foregroundStyle(Color.quiet)
        }
        .padding(.horizontal, 24).padding(.bottom, 24)
        .onAppear { level = model.prefs["backlight"] as? Double ?? 0.45 }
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
                .onEnded { _ in model.set("backlight", level) })
        }
        .frame(width: 104, height: 306).clipShape(RoundedRectangle(cornerRadius: 34))
        .accessibilityElement().accessibilityLabel("Backlight").accessibilityValue(level.formatted(.percent.precision(.fractionLength(0))))
        .accessibilityAdjustableAction { level = min(1, max(0, level + ($0 == .increment ? 0.1 : -0.1))); model.set("backlight", level) }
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
        let done = model.state.conn == .connected || model.state.conn == .unauth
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
            Text(done ? "Connected" : "Looking for Pocket").font(.title2.weight(.semibold))
            Text(done ? (model.demo ? "Demo pairing" : "Your Pocket is ready.") : "Keep it on and nearby. Tap Pair if your iPhone asks.")
                .font(.subheadline).foregroundStyle(Color.quiet).multilineTextAlignment(.center)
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
            Button(draft.button) { dismiss(); model.finish(draft.done) }.buttonStyle(PrimaryStyle())
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel") { dismiss() }.buttonStyle(PrimaryStyle(soft: true))
        }
        .padding(22)
        .presentationDetents([.medium, .large]).presentationBackground(Color.block)
        .onAppear { focused = true }
    }
}
