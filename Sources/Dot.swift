import MessageUI
import SwiftUI
import UserNotifications

/// A message typed on Pocket for your ChatGPT dot. iOS always leaves the final Send to you.
struct DotMessage: Identifiable, Equatable {
    enum State: UInt8 { case onPhone = 1, sent = 2, cancelled = 3, copied = 4 }
    let id: UInt8
    let name: String, text: String
}

/// Joins the parts of a message from Pocket: version, type, id, part, count, text. The first line is the dot's name.
struct DotParts {
    private var id: UInt8 = 0, next: UInt8 = 0
    private var data = Data()

    mutating func add(_ frame: Data) -> DotMessage? {
        let f = [UInt8](frame)
        guard f.count > 5, f[0] == Channel.version, f[1] == Channel.dot, f[4] > 0, f[3] < f[4] else { return nil }
        if f[3] == 0 { id = f[2]; next = 0; data = Data() }
        guard f[2] == id, f[3] == next, data.count + f.count - 5 <= Channel.maxText else { next = 255; return nil }
        data.append(contentsOf: f[5...])
        next += 1
        guard next == f[4] else { return nil }
        next = 255
        let text = String(decoding: data, as: UTF8.self)
        guard let cut = text.firstIndex(of: "\n") else { return nil }
        let body = String(text[text.index(after: cut)...])
        return body.isEmpty ? nil : DotMessage(id: id, name: String(text[..<cut].prefix(24)), text: body)
    }
}

/// Shows an alert when a message arrives while PocketLink is in the background, and hands it over on a tap.
final class DotAlerts: NSObject, UNUserNotificationCenterDelegate {
    var onOpen: ((DotMessage) -> Void)?
    private let center = UNUserNotificationCenter.current()

    override init() {
        super.init()
        center.delegate = self
    }
    func askPermission() { center.requestAuthorization(options: [.alert, .sound]) { _, _ in } }

    func show(_ m: DotMessage) {
        let c = UNMutableNotificationContent()
        c.title = "Send to \(m.name)"
        c.body = "Tap to open your message, ready to send."
        c.sound = .default
        c.userInfo = ["id": Int(m.id), "name": m.name, "text": m.text]
        center.add(UNNotificationRequest(identifier: "dot", content: c, trigger: nil))  // a newer one replaces it
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        let i = response.notification.request.content.userInfo
        if let id = i["id"] as? Int, let name = i["name"] as? String, let text = i["text"] as? String {
            DispatchQueue.main.async { [weak self] in self?.onOpen?(DotMessage(id: UInt8(truncatingIfNeeded: id), name: name, text: text)) }
        }
        done()
    }
}

/// Apple's own message sheet, filled in. Nothing is sent until you tap Send.
struct MessageSheet: UIViewControllerRepresentable {
    let to: String, text: String
    let done: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(done) }
    func makeUIViewController(context: Context) -> MFMessageComposeViewController {
        let v = MFMessageComposeViewController()
        v.recipients = [to]
        v.body = text
        v.messageComposeDelegate = context.coordinator
        return v
    }
    func updateUIViewController(_ v: MFMessageComposeViewController, context: Context) {}

    final class Coordinator: NSObject, MFMessageComposeViewControllerDelegate {
        let done: (Bool) -> Void
        init(_ done: @escaping (Bool) -> Void) { self.done = done }
        func messageComposeViewController(_ c: MFMessageComposeViewController, didFinishWith result: MessageComposeResult) { done(result == .sent) }
    }
}
