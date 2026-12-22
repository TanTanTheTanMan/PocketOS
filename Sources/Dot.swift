import Foundation
import Security
import SwiftUI

/// A message typed on Pocket for your ChatGPT dot.
struct DotMessage: Equatable {
    enum State: UInt8 { case onPhone = 1, sent = 2, failed = 3, notSetUp = 4 }
    let id: UInt8
    let name: String, text: String
}

/// Joins the parts of a message from Pocket: version, type, id, part, count, text.
struct Parts {
    let type: UInt8
    init(_ type: UInt8) { self.type = type }
    private var id: UInt8 = 0, next: UInt8 = 0
    private var data = Data()

    mutating func add(_ frame: Data) -> (id: UInt8, text: String)? {
        let f = [UInt8](frame)
        guard f.count > 5, f[0] == Channel.version, f[1] == type, f[4] > 0, f[3] < f[4] else { return nil }
        if f[3] == 0 { id = f[2]; next = 0; data = Data() }
        guard f[2] == id, f[3] == next, data.count + f.count - 5 <= Channel.maxText else { next = 255; return nil }
        data.append(contentsOf: f[5...])
        next += 1
        guard next == f[4] else { return nil }
        next = 255
        return (id, String(decoding: data, as: UTF8.self))
    }
}

/// The first line is the dot's name.
struct DotParts {
    private var parts = Parts(Channel.dot)

    mutating func add(_ frame: Data) -> DotMessage? {
        guard let (id, text) = parts.add(frame) else { return nil }
        guard let cut = text.firstIndex(of: "\n") else { return nil }
        let body = String(text[text.index(after: cut)...])
        return body.isEmpty ? nil : DotMessage(id: id, name: String(text[..<cut].prefix(24)), text: body)
    }
}

struct SlackMessage: Decodable {
    let ts: String
    let user: String?, text: String?, subtype: String?
    let reply_count: Int?
    let reply_users: [String]?
}

struct DotReply: Equatable {
    let seconds: UInt32, micros: UInt32
    let text: String

    /// Pocket uses the time as the reply's identity, so an edited reply replaces the old one.
    var payload: Data {
        var d = Data()
        for v in [seconds, micros] { for k in 0..<4 { d.append(UInt8(truncatingIfNeeded: v >> (8 * k))) } }
        return d + Channel.utf8(text, limit: 900)
    }
}

/// Talks to your dot in its Slack direct message, as you: dots ignore messages from bots.
/// The token stays in this iPhone's Keychain and goes only to slack.com.
final class SlackRelay {
    struct Account: Codable { let token: String, channel: String, me: String }
    struct Failure: Error { let text: String }

    private static let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "slack"]
    private(set) var account: Account?
    private var dotID: String?
    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 12
        return URLSession(configuration: c)
    }()

    init() {
        var out: CFTypeRef?
        let query = Self.item.merging([kSecReturnData as String: true]) { $1 }
        if SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let d = out as? Data {
            account = try? JSONDecoder().decode(Account.self, from: d)
        }
    }

    func forget() {
        SecItemDelete(Self.item as CFDictionary)
        account = nil
        dotID = nil
    }

    /// Checks everything without posting, then saves.
    func connect(token raw: String, link: String) async throws {
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.hasPrefix("xoxp-") else { throw Failure(text: "Use the User OAuth Token. It starts with xoxp-") }
        guard let channel = Self.directMessage(in: link) else { throw Failure(text: "That isn't a link to a direct message") }
        struct Me: Decodable { let user_id: String }
        let me: Me = try await call("auth.test", token: token)
        let _: Messages = try await call("conversations.history", ["channel": channel, "limit": "1"], token: token)
        let new = Account(token: token, channel: channel, me: me.user_id)
        forget()
        // Pocket may wake the app while the iPhone is locked.
        let add = Self.item.merging([kSecValueData as String: try JSONEncoder().encode(new),
                                     kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 }
        guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { throw Failure(text: "Couldn't save it in the Keychain") }
        account = new
    }

    func post(_ text: String) async throws {
        guard let a = account else { throw Failure(text: "Slack isn't connected") }
        struct Posted: Decodable { let ts: String }
        // A dot only answers when it is mentioned. A mention code typed in the app wins over the ID found in the chat.
        let typed = Self.mentionID(in: UserDefaults.standard.string(forKey: Self.mentionKey) ?? "")
        if typed == nil, dotID == nil {
            let recent: Messages = try await call("conversations.history", ["channel": a.channel, "limit": "15"], token: a.token)
            dotID = Self.other(in: recent.messages, me: a.me)
        }
        guard let id = typed ?? dotID else { throw Failure(text: "Get one answer from your dot in Slack first") }
        let _: Posted = try await call("chat.postMessage", ["channel": a.channel, "text": Self.mention(id) + " " + Self.escape(text)], token: a.token)
    }

    /// The dot's latest answers from the past day, in the conversation and in threads under it. Oldest first.
    func replies() async throws -> [DotReply] {
        guard let a = account else { return [] }
        let oldest = String(Int(Date().timeIntervalSince1970) - 86400)
        let main: Messages = try await call("conversations.history", ["channel": a.channel, "oldest": oldest, "limit": "15"], token: a.token)
        var all = main.messages
        for m in main.messages.filter({ ($0.reply_count ?? 0) > 0 }).prefix(3) {
            let thread: Messages = try await call("conversations.replies", ["channel": a.channel, "ts": m.ts, "oldest": oldest, "limit": "100"], token: a.token)
            all += thread.messages.filter { $0.ts != m.ts }
        }
        return Self.answers(all, me: a.me)
    }

    // MARK: Pieces that can be tested

    struct Messages: Decodable { let messages: [SlackMessage] }

    static func answers(_ all: [SlackMessage], me: String) -> [DotReply] {
        let found: [DotReply] = all.compactMap { m in
            let t = m.ts.split(separator: ".")
            guard m.user != me, m.subtype == nil || m.subtype == "bot_message" || m.subtype == "thread_broadcast",
                  t.count == 2, let s = UInt32(t[0]), let u = UInt32(t[1]) else { return nil }
            let text = plain(m.text ?? "")
            return DotReply(seconds: s, micros: u, text: text.isEmpty ? "[Open Slack to see this one]" : text)
        }
        return Array(found.sorted { ($0.seconds, $0.micros) < ($1.seconds, $1.micros) }.suffix(6))
    }

    /// A direct message has two people, so whoever is not you is the dot.
    static func other(in messages: [SlackMessage], me: String) -> String? {
        messages.lazy.flatMap { [$0.user].compactMap { $0 } + ($0.reply_users ?? []) }.first { $0 != me && $0 != "USLACKBOT" }
    }

    static let mentionKey = "dotMention"

    /// Takes <@B0123456789> or just the ID.
    static func mentionID(in code: String) -> String? {
        code.range(of: "\\b[UWB][A-Z0-9]{8,}\\b", options: .regularExpression).map { String(code[$0]) }
    }

    /// Slack shows <@B...> as raw text, and the dot answers to a plain @B... instead.
    static func mention(_ id: String) -> String { id.hasPrefix("B") ? "@\(id)" : "<@\(id)>" }

    static func directMessage(in link: String) -> String? {
        link.range(of: "\\bD[A-Z0-9]{8,}\\b", options: .regularExpression).map { String(link[$0]) }
    }

    /// Slack reads <...> as mentions and links, so what you typed must not contain any.
    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
    static func plain(_ s: String) -> String {
        s.replacingOccurrences(of: "<@[^>]*>\\s*", with: "", options: .regularExpression)
            .replacingOccurrences(of: "<[^>|]*\\|([^>]*)>", with: "$1", options: .regularExpression)
            .replacingOccurrences(of: "<([^>]*)>", with: "$1", options: .regularExpression)
            .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func form(_ fields: [String: String]) -> Data {
        var safe = CharacterSet.alphanumerics
        safe.insert(charactersIn: "-._~")
        return Data(fields.map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: safe) ?? "")" }.joined(separator: "&").utf8)
    }

    private struct Envelope: Decodable { let ok: Bool; let error: String? }

    private func call<T: Decodable>(_ method: String, _ fields: [String: String] = [:], token: String) async throws -> T {
        var r = URLRequest(url: URL(string: "https://slack.com/api/\(method)")!)
        r.httpMethod = "POST"
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.httpBody = Self.form(fields)
        guard let (data, _) = try? await session.data(for: r) else { throw Failure(text: "Couldn't reach Slack") }
        guard let e = try? JSONDecoder().decode(Envelope.self, from: data) else { throw Failure(text: "Slack is busy. Try again soon.") }
        guard e.ok else {
            switch e.error ?? "" {
            case "invalid_auth", "not_authed", "token_revoked", "account_inactive", "token_expired": throw Failure(text: "Slack refused the token")
            case "missing_scope": throw Failure(text: "The Slack app needs chat:write and im:history")
            case "channel_not_found": throw Failure(text: "Slack can't find that conversation")
            default: throw Failure(text: "Slack said no: \(e.error ?? "unknown")")
            }
        }
        guard let out = try? JSONDecoder().decode(T.self, from: data) else { throw Failure(text: "Slack sent something unexpected") }
        return out
    }
}

struct SlackSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SlackRelay.mentionKey) private var mention = ""
    @State private var token = ""
    @State private var link = ""
    @State private var problem = ""
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.slackReady ? "Dot connected" : "Connect your dot").font(.title3.weight(.semibold))
            TextField("Mention code (@...)", text: $mention)
                .textInputAutocapitalization(.characters).autocorrectionDisabled()
                .padding(14).background(Color.card, in: RoundedRectangle(cornerRadius: 16))
            if !mention.isEmpty, SlackRelay.mentionID(in: mention) == nil {
                Text("That isn't a mention code").font(.footnote).foregroundStyle(.orange)
            }
            if !model.slackReady {
                SecureField("Slack token (xoxp-...)", text: $token)
                    .padding(14).background(Color.card, in: RoundedRectangle(cornerRadius: 16))
                TextField("Slack link to your dot's chat", text: $link)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .padding(14).background(Color.card, in: RoundedRectangle(cornerRadius: 16))
                if !problem.isEmpty { Text(problem).font(.footnote).foregroundStyle(.orange) }
                Button(busy ? "Checking..." : "Connect") {
                    busy = true
                    Task { @MainActor in
                        problem = await model.connectSlack(token: token, link: link) ?? ""
                        busy = false
                        if problem.isEmpty { dismiss() }
                    }
                }.buttonStyle(PrimaryStyle()).disabled(busy || token.isEmpty || link.isEmpty)
            } else {
                Button("Disconnect") { model.disconnectSlack(); dismiss() }.buttonStyle(PrimaryStyle())
            }
            Button("Close") { dismiss() }.buttonStyle(PrimaryStyle(soft: true))
        }
        .padding(22)
        .presentationDetents([.medium, .large]).presentationBackground(Color.block)
    }
}
