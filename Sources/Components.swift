import SwiftUI

extension Color {
    static let card = Color(white: 0.045), block = Color(white: 0.11), swatch = Color(white: 0.2)
    static let hairline = Color(white: 0.155), quiet = Color(white: 0.57), faint = Color(white: 0.4)
}

func toneColor(_ tone: String) -> Color {
    switch tone {
    case "ok": return .green
    case "warn": return .orange
    case "bad": return .red
    default: return .faint
    }
}

struct Dot: View {
    let tone: String
    var body: some View { Circle().fill(toneColor(tone)).frame(width: 7, height: 7) }
}

struct StatusPill: View {
    let text: String
    let tone: String
    var body: some View {
        HStack(spacing: 7) { Dot(tone: tone); Text(text) }
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 13).padding(.vertical, 6)
            .overlay(Capsule().stroke(Color(white: 0.24)))
            .accessibilityElement(children: .combine)
    }
}

struct AlertRow: View {
    let text: String
    let tone: String
    var body: some View {
        HStack(spacing: 12) { Dot(tone: tone); Text(text).font(.subheadline); Spacer(minLength: 0) }
            .padding(16)
            .background(Color.block, in: RoundedRectangle(cornerRadius: 14))
    }
}

/// Outlined card used for stats and lists.
struct Outline: ViewModifier {
    var padding: CGFloat = 16
    func body(content: Content) -> some View {
        content.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.card, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.hairline))
    }
}
extension View {
    func outlined(_ padding: CGFloat = 16) -> some View { modifier(Outline(padding: padding)) }
}

struct SectionTitle: View {
    let text: String
    var body: some View {
        Text(text).font(.headline).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 16)
            .accessibilityAddTraits(.isHeader)
    }
}

struct PillStyle: ButtonStyle {
    var solid = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.footnote.weight(.bold))
            .padding(.horizontal, 15).padding(.vertical, 9)
            .foregroundStyle(!enabled ? Color.faint : solid ? .black : .white)
            .background(!enabled ? Color(white: 0.145) : solid ? .white : Color(white: 0.28), in: Capsule())
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Capsule().inset(by: -6))
    }
}

struct PrimaryStyle: ButtonStyle {
    var soft = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.body.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 52)
            .foregroundStyle(!enabled ? Color.faint : soft ? .white : .black)
            .background(!enabled ? Color.block : soft ? Color.swatch : .white, in: Capsule())
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// White track with a black knob, to stay monotone.
struct MonoToggle: ToggleStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        Button { withAnimation(.snappy(duration: 0.22)) { configuration.isOn.toggle() } } label: {
            HStack {
                configuration.label
                Spacer(minLength: 12)
                Capsule().fill(configuration.isOn ? Color.white : Color.swatch).frame(width: 52, height: 32)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle().fill(configuration.isOn ? Color.black : .white).padding(2)
                    }
                    .opacity(enabled ? 1 : 0.35)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

struct Swatch: View {
    let icon: String
    var active = true
    var body: some View {
        Image(systemName: icon).font(.title3).foregroundStyle(active ? Color.white : Color.faint)
            .frame(width: 72, height: 72).background(active ? Color.swatch : Color(white: 0.14))
            .accessibilityHidden(true)
    }
}

struct Meter: View {
    let value: Double
    var tint = Color.white
    var body: some View {
        GeometryReader { g in
            Capsule().fill(Color.hairline)
            Capsule().fill(tint).frame(width: g.size.width * min(1, max(0, value)))
        }
        .frame(height: 5).accessibilityHidden(true)
    }
}

struct BigNumber: View {
    let value: String
    var unit = ""
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(value).font(.system(size: 36, weight: .light)).monospacedDigit()
            if !unit.isEmpty { Text(unit).font(.footnote).foregroundStyle(Color.quiet) }
        }
        .lineLimit(1).minimumScaleFactor(0.6)
    }
}

/// Tick gauge for Bluetooth signal, -100 to -40 dBm.
struct SignalGauge: View {
    let rssi: Int?
    var body: some View {
        let level = rssi.map { min(1, max(0, Double($0 + 100) / 60)) } ?? -1
        Canvas { context, size in
            let count = 33, r = size.width * 0.34, c = CGPoint(x: size.width / 2, y: size.height - 14)
            for i in 0..<count {
                let t = Double(i) / Double(count - 1), a = .pi * (1 - t)
                let outer = r + (abs(t - level) < 0.05 ? 18 : 11)
                var p = Path()
                p.move(to: CGPoint(x: c.x + r * cos(a), y: c.y - r * sin(a)))
                p.addLine(to: CGPoint(x: c.x + outer * cos(a), y: c.y - outer * sin(a)))
                context.stroke(p, with: .color(t <= level ? .white : Color(white: 0.23)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
            }
        }
        .frame(height: 84)
        .overlay(alignment: .bottom) {
            VStack(spacing: 0) {
                Text(rssi.map(String.init) ?? "—").font(.system(size: 22, weight: .light)).monospacedDigit()
                Text(rssi == nil ? " " : "dBm").font(.caption2).foregroundStyle(Color.quiet)
            }
        }
        .accessibilityElement().accessibilityLabel("Signal").accessibilityValue(rssi.map { "\($0) dBm" } ?? "Unknown")
    }
}

struct Lead: View {
    let icon: String, title: String, text: String
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 32)).frame(width: 76, height: 76)
                .background(LinearGradient(colors: [Color(white: 0.23), Color(white: 0.14)], startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 20))
                .padding(.bottom, 8).accessibilityHidden(true)
            Text(title).font(.title2.weight(.semibold))
            Text(text).font(.subheadline).foregroundStyle(Color.quiet).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }
}
