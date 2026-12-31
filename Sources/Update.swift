import SwiftUI
import UniformTypeIdentifiers

/// A signed update made by host/pocket_update.py. Only Pocket can judge the signature; this app just carries the file.
struct UpdateFile {
    let version: String, manifest: Data, image: Data
    static let piece = 990

    init?(_ data: Data) {
        let d = Data(data)
        guard d.count > 12, d.prefix(8) == Data("PUPD1\0\0\0".utf8) else { return nil }
        let size = (0..<4).reduce(0) { $0 | Int(d[8 + $1]) << (8 * $1) }
        struct Manifest: Decodable { let firmware_version: String; let image_size: Int }
        guard size > 0, size <= Channel.maxText, d.count > 12 + size, let m = try? JSONDecoder().decode(Manifest.self, from: d[12..<(12 + size)]),
              m.image_size == d.count - 12 - size else { return nil }
        version = m.firmware_version
        manifest = Data(d[12..<(12 + size)])
        image = Data(d[(12 + size)...])
    }
    func part(at offset: Int) -> Data { withUnsafeBytes(of: UInt32(offset).littleEndian) { Data($0) } + image.dropFirst(offset).prefix(Self.piece) }
}

/// Offers the file, waits for the tap on Pocket, then sends it. Pocket checks the whole image before it may start.
@MainActor final class Updater: ObservableObject {
    @Published private(set) var file: UpdateFile?
    @Published private(set) var note = ""
    @Published private(set) var sent = 0
    @Published private(set) var sending = false
    var send: ((Message, Data) async -> Reply)?
    private var go = false

    func open(_ url: URL) {
        let mine = url.startAccessingSecurityScopedResource()
        defer { if mine { url.stopAccessingSecurityScopedResource() } }
        file = ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) < 8 << 20 ? (try? Data(contentsOf: url)).flatMap(UpdateFile.init) : nil
        sent = 0
        note = file == nil ? "That isn't a Pocket update." : ""
    }

    func offer() async {
        guard let file, let send, !sending else { return }
        go = false
        switch await send(.updateOffer, file.manifest) {
        case .ok: if sent > 0 { go = true; await stream() } else { note = "Tap Install on Pocket" }
        case .locked: note = "Unlock Pocket first"
        case .rejected: sent = 0; note = "Pocket refused it. Look at Updates on Pocket."
        case .unsupported: note = "This Pocket needs an update over USB first."
        default: note = "Pocket didn't answer"
        }
    }

    /// What Pocket says: "G<offset>" after the tap, "X" to stop.
    func told(_ text: String) {
        if text.hasPrefix("G"), let at = Int(text.dropFirst()) { sent = at; go = true; Task { await stream() } }
        else { go = false; sent = 0; note = "Stopped on Pocket" }
    }

    private func stream() async {
        guard let file, let send, !sending else { return }
        sending = true
        note = "Sending"
        UIApplication.shared.isIdleTimerDisabled = true
        defer { sending = false; UIApplication.shared.isIdleTimerDisabled = false }
        var misses = 0
        while go, sent < file.image.count, misses < 8 {
            // Three on their way at once: more would overflow what Pocket can hold.
            let offsets = (0..<3).map { sent + $0 * UpdateFile.piece }.filter { $0 < file.image.count }
            let jobs = offsets.map { at in Task { await send(.updateData, file.part(at: at)) == .ok } }
            var good = true
            for (at, job) in zip(offsets, jobs) {
                let ok = await job.value
                if good, ok { sent = min(file.image.count, at + UpdateFile.piece) } else { good = false }
            }
            misses = good ? 0 : misses + 1
        }
        if sent >= file.image.count { note = "Done. Tap Restart on Pocket."; sent = 0; self.file = nil }
        else if go { note = "The connection was lost. Send again to go on." }
    }
}

struct UpdateSheet: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var updater: Updater
    @State private var picking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(updater.file.map { "Version \($0.version)" } ?? "Update Pocket").font(.title3.weight(.semibold))
            if let f = updater.file, updater.sending || updater.sent > 0 { ProgressView(value: Double(updater.sent), total: Double(f.image.count)).tint(.white) }
            if !updater.note.isEmpty { Text(updater.note).font(.footnote).foregroundStyle(Color.quiet) }
            if updater.file != nil, !updater.sending { Button("Send to Pocket") { Task { await updater.offer() } }.buttonStyle(PrimaryStyle()) }
            if !updater.sending { Button("Choose file") { picking = true }.buttonStyle(PrimaryStyle(soft: updater.file != nil)) }
        }
        .padding(22)
        .presentationDetents([.medium]).presentationBackground(Color.block)
        .interactiveDismissDisabled(updater.sending)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.data]) { if case .success(let url) = $0 { updater.open(url) } }
    }
}
