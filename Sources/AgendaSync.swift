import EventKit
import Foundation

/// Reads upcoming events and open reminders and formats a short summary for Pocket. Nothing is stored or sent anywhere else.
final class AgendaSync {
    private let store = EKEventStore()
    var onChange: (() -> Void)?

    init() {
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in self?.onChange?() }
    }

    static func allowed(_ type: EKEntityType) -> Bool { EKEventStore.authorizationStatus(for: type) == .fullAccess }
    static func undecided(_ type: EKEntityType) -> Bool { EKEventStore.authorizationStatus(for: type) == .notDetermined }
    func requestPermission(_ type: EKEntityType) {
        let done: (Bool, Error?) -> Void = { [weak self] _, _ in DispatchQueue.main.async { self?.onChange?() } }
        if type == .event { store.requestFullAccessToEvents(completion: done) } else { store.requestFullAccessToReminders(completion: done) }
    }

    struct Item { let reminder: Bool, day: Int, start: Int, end: Int, title: String }

    /// `eventDays` or `reminderDays` nil means that part is off. Zero reminder days means every open reminder.
    @MainActor func summary(eventDays: Int?, reminderDays: Int?) async -> String {
        let now = Date(), calendar = Calendar.current, midnight = calendar.startOfDay(for: now)
        var items: [Item] = []
        if let days = eventDays, Self.allowed(.event), let until = calendar.date(byAdding: .day, value: days, to: midnight) {
            let found = store.events(matching: store.predicateForEvents(withStart: now, end: until, calendars: nil))
            for e in found.sorted(by: { $0.startDate < $1.startDate }).prefix(14) where e.status != .canceled {
                let start = max(e.startDate, midnight)  // one that began earlier shows under today
                let place = (e.location ?? "").split(separator: "\n").first.map { " @ \($0)" } ?? ""
                let sameDay = calendar.isDate(e.endDate, inSameDayAs: start)
                items.append(Item(reminder: false, day: Self.day(start, calendar), start: e.isAllDay ? -1 : Self.minute(start, calendar),
                                  end: e.isAllDay ? -1 : sameDay ? Self.minute(e.endDate, calendar) : 1440, title: (e.title ?? "") + place))
            }
        }
        if let days = reminderDays, Self.allowed(.reminder) {
            let until = days == 0 ? nil : calendar.date(byAdding: .day, value: days, to: midnight)
            let match = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: until, calendars: nil)
            let found: [EKReminder] = await withCheckedContinuation { c in store.fetchReminders(matching: match) { c.resume(returning: $0 ?? []) } }
            let due = found.map { ($0, $0.dueDateComponents.flatMap { calendar.date(from: $0) }) }
                .filter { days == 0 || $0.1 != nil }
                .sorted { ($0.1 ?? .distantFuture) < ($1.1 ?? .distantFuture) }
            for (r, date) in due.prefix(12) {
                items.append(Item(reminder: true, day: date.map { Self.day($0, calendar) } ?? 0,
                                  start: r.dueDateComponents?.hour == nil ? -1 : date.map { Self.minute($0, calendar) } ?? -1, end: -1, title: r.title ?? ""))
            }
        }
        return Self.message(items, now: now)
    }

    static func day(_ date: Date, _ calendar: Calendar) -> Int {
        Int(floor((date.timeIntervalSince1970 + Double(calendar.timeZone.secondsFromGMT(for: date))) / 86400))
    }
    static func minute(_ date: Date, _ calendar: Calendar) -> Int {
        calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
    }

    /// Same layout as parse_agenda in core/system/agenda.cpp. Stops at whole lines that fit one message.
    static func message(_ items: [Item], now: Date, limit: Int = Channel.maxText) -> String {
        var out = "C1\n\(Int(now.timeIntervalSince1970))"
        for i in items {
            let ascii = (i.title.applyingTransform(.toLatin, reverse: false)?.applyingTransform(.stripDiacritics, reverse: false) ?? i.title)
                .unicodeScalars.filter { (32...126).contains($0.value) }.map(String.init).joined().trimmingCharacters(in: .whitespaces)
            let title = ascii.isEmpty ? (i.reminder ? "Reminder" : "Event") : String(ascii.prefix(48))
            let line = i.reminder ? "\nR,\(i.day),\(i.start),\(title)" : "\nE,\(i.day),\(i.start),\(i.end),\(title)"
            if out.utf8.count + line.utf8.count > limit { break }
            out += line
        }
        return out
    }
}
