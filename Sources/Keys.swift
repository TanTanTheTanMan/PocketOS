import SwiftUI

/// One key on Pocket's macro pad: a name, one shortcut and a picture. Pocket shows the shortcut and asks before using it.
struct MacroKey: Codable, Equatable, Identifiable {
    var id = UUID()
    var title = "", modifiers = 1, key = 6, icon = "Commands"

    static let holds = ["Ctrl", "Shift", "Alt", "Win"]
    /// USB keyboard numbers.
    struct Key { let name: String, code: Int }
    static let keys: [Key] = {
        var all: [Key] = []
        for (i, c) in "ABCDEFGHIJKLMNOPQRSTUVWXYZ1234567890".enumerated() { all.append(Key(name: String(c), code: 4 + i)) }
        for n in 1...12 { all.append(Key(name: "F\(n)", code: 57 + n)) }
        for n in 13...24 { all.append(Key(name: "F\(n)", code: 91 + n)) }
        let rest: KeyValuePairs = ["Enter": 40, "Esc": 41, "Backspace": 42, "Tab": 43, "Space": 44, "-": 45, "=": 46, "[": 47, "]": 48, "\\": 49, ";": 51, "'": 52, "`": 53, ",": 54,
                                   ".": 55, "/": 56, "Print Screen": 70, "Pause": 72, "Insert": 73, "Home": 74, "Page Up": 75, "Delete": 76, "End": 77, "Page Down": 78,
                                   "Right": 79, "Left": 80, "Down": 81, "Up": 82]
        for (name, code) in rest { all.append(Key(name: name, code: code)) }
        return all
    }()
    /// Pictures Pocket has, by the name of the standard key that uses them.
    static let icons = ["Commands", "Copy", "Paste", "Undo", "Snip", "Switch app", "Desktop", "Task view", "Emoji", "Lock PC", "Back", "Next", "Start show", "Black", "End show",
                        "Reload", "New tab", "Close tab", "Find", "Find file", "Terminal", "Build", "Search all", "Save"]

    var shortcut: String {
        let held = Self.holds.indices.filter { modifiers >> $0 & 1 == 1 }.map { Self.holds[$0] }
        return (held + [Self.keys.first { $0.code == key }?.name ?? "?"]).joined(separator: " + ")
    }
    var usable: Bool { !StreetTile.ascii(title, limit: 14).isEmpty }
    static func message(_ keys: [MacroKey]) -> String {
        keys.prefix(9).map { "\(String(decoding: StreetTile.ascii($0.title, limit: 14), as: UTF8.self))\t\($0.modifiers)\t\($0.key)\t\($0.icon)" }.joined(separator: "\n")
    }

    static func load() -> [MacroKey] { UserDefaults.standard.data(forKey: "macroKeys").flatMap { try? JSONDecoder().decode([MacroKey].self, from: $0) } ?? [] }
    static func save(_ keys: [MacroKey]) { UserDefaults.standard.set(try? JSONEncoder().encode(keys), forKey: "macroKeys") }
}

struct KeysSheet: View {
    @EnvironmentObject var model: AppModel
    @State private var keys = MacroKey.load()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 10) {
                    ForEach($keys) { $k in
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                TextField("Name", text: $k.title).font(.body.weight(.semibold))
                                    .onChange(of: k.title) { _, new in if new.count > 14 { k.title = String(new.prefix(14)) } }
                                Button { keys.removeAll { $0.id == k.id } } label: { Image(systemName: "trash").foregroundStyle(Color.quiet).frame(width: 44, height: 44) }
                                    .accessibilityLabel("Remove \(k.title)")
                            }
                            HStack(spacing: 6) {
                                ForEach(MacroKey.holds.indices, id: \.self) { i in
                                    let on = k.modifiers >> i & 1 == 1
                                    Button(MacroKey.holds[i]) { k.modifiers ^= 1 << i }
                                        .font(.footnote.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 40)
                                        .foregroundStyle(on ? .black : .white).background(on ? .white : Color.swatch, in: Capsule())
                                        .accessibilityAddTraits(on ? .isSelected : [])
                                }
                                Picker("Key", selection: $k.key) { ForEach(MacroKey.keys, id: \.code) { Text($0.name).tag($0.code) } }.labelsHidden().tint(.white)
                            }
                            HStack {
                                Text(k.shortcut).font(.footnote).foregroundStyle(Color.quiet)
                                Spacer()
                                Picker("Icon", selection: $k.icon) { ForEach(MacroKey.icons, id: \.self) { Text($0).tag($0) } }.labelsHidden().tint(Color.quiet)
                            }
                        }
                        .outlined()
                    }
                    if keys.count < 9 { Button("Add key") { keys.append(MacroKey()) }.buttonStyle(PrimaryStyle(soft: true)) }
                    let why = model.state.blockReason("link")
                    Button(keys.isEmpty ? "Use the standard keys" : "Send to Pocket") { model.sendKeys(keys) }
                        .buttonStyle(PrimaryStyle()).disabled(!why.isEmpty || !keys.allSatisfy(\.usable))
                    if !why.isEmpty { Text(why).font(.footnote).foregroundStyle(Color.quiet) }
                }
                .padding(20)
            }
            .background(Color.black)
            .navigationTitle("Macro keys").navigationBarTitleDisplayMode(.inline)
        }
        .onChange(of: keys) { _, new in MacroKey.save(new) }
        .modifier(ToastLayer())
    }
}
