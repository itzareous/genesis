import AppKit
import EventKit

/// The Mac's calendars in the bar: what's next (with its Join link), today's agenda, finding an event, and adding one
/// from a line of text ("new event lunch with Sam tomorrow 1pm"). Access is asked for the first time it's needed.
@MainActor
final class BarCalendar: BarProvider {
    private let store = EKEventStore()
    private weak var bar: BarModel?
    private var events: [EKEvent] = []
    private var loaded = Date.distantPast
    private var observer: Any?

    init(bar: BarModel) {
        self.bar = bar
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.loaded = .distantPast }
        }
    }

    private var allowed: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }
    private var undecided: Bool { EKEventStore.authorizationStatus(for: .event) == .notDetermined }

    /// The next eight days, kept for a minute (or until the calendar changes).
    private func load() {
        guard allowed, Date().timeIntervalSince(loaded) > 60 else { return }
        let start = Calendar.current.startOfDay(for: Date())
        let end = Calendar.current.date(byAdding: .day, value: 8, to: start)!
        let calendars = store.calendars(for: .event)
        events = store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: calendars))
            .filter { $0.status != .canceled }
            .sorted { $0.startDate < $1.startDate }
        loaded = Date()
    }

    private static let words = ["calendar", "cal", "today", "agenda", "schedule", "meetings", "events", "tomorrow", "next meeting", "upcoming"]
    private static let newPrefixes = ["new event", "add event", "create event", "new meeting", "add to calendar", "event", "meeting", "cal"]

    // MARK: Results

    func suggestions() -> [BarItem] {
        guard allowed else { return [] }
        load()
        // What's on now or in the next three hours.
        let now = Date()
        return events.filter { !$0.isAllDay && $0.endDate > now && $0.startDate < now.addingTimeInterval(3 * 3600) }
            .prefix(2).map { row($0, section: "Suggestions") }
    }

    func items(for q: String) -> [BarItem] {
        let lower = q.lowercased()
        let wants = Self.words.map { barMatch(lower, $0) }.max() ?? 0
        var out: [BarItem] = []
        if let new = newEvent(q) { out.append(new) }
        if !allowed {
            if wants >= 75 || !out.isEmpty {
                out.append(connect())
            }
            return out
        }
        load()
        let now = Date()
        if wants >= 75 {
            // The agenda: what's left of today, then tomorrow if today's done.
            let cal = Calendar.current
            let tomorrow = lower.hasPrefix("tom")
            var list = events.filter { tomorrow ? cal.isDateInTomorrow($0.startDate) : (cal.isDateInToday($0.startDate) && $0.endDate > now) }
            if list.isEmpty && !tomorrow { list = events.filter { cal.isDateInTomorrow($0.startDate) } }
            if list.isEmpty {
                out.append(BarItem(id: "cal:empty", section: "Calendar", title: tomorrow ? "Nothing tomorrow" : "Nothing else today", subtitle: "Your calendar is clear",
                                   kind: "Calendar", icon: .symbol("calendar", .red),
                                   actions: [BarAction(title: "Open Calendar", symbol: "calendar") { Self.openCalendar() }], score: 80))
            }
            out += list.prefix(8).map { row($0, score: 85) }
        } else if q.count >= 3 {
            out += events.compactMap { e -> BarItem? in
                let s = barMatch(q, e.title ?? "")
                return s >= 55 ? row(e, score: s) : nil
            }.prefix(4)
        }
        return out
    }

    private func connect() -> BarItem {
        BarItem(id: "cal:connect", section: "Calendar", title: "Connect Your Calendar", subtitle: undecided ? "So the bar can show and add events" : "Allow Genesis in Privacy & Security › Calendars",
                kind: "Calendar", icon: .symbol("calendar.badge.plus", .red),
                actions: [BarAction(title: "Connect", symbol: "calendar.badge.plus", keepsOpen: true) { [weak self] in self?.askAccess() }], score: 80)
    }

    private func askAccess() {
        if !undecided {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!)
            return
        }
        Task { @MainActor in
            let ok = (try? await store.requestFullAccessToEvents()) ?? false
            loaded = .distantPast
            bar?.flash(ok ? "Calendar connected" : "Calendar not allowed")
            bar?.refresh()
        }
    }

    // MARK: One event

    private func row(_ e: EKEvent, section: String = "Calendar", score: Double = 80) -> BarItem {
        let now = Date()
        let live = e.startDate <= now && e.endDate > now
        let join = Self.meetingLink(e)
        var actions: [BarAction] = []
        if let join {
            actions.append(BarAction(title: "Join Meeting", symbol: "video.fill") { NSWorkspace.shared.open(join) })
        }
        actions += [
            BarAction(title: "Open in Calendar", symbol: "calendar", shortcut: join == nil ? nil : BarShortcut(key: "o")) { Self.openCalendar(e) },
            BarAction(title: "Copy Details", symbol: "doc.on.doc", shortcut: BarShortcut(key: "c", shift: true), keepsOpen: true) { [weak self] in
                barCopy(Self.details(e))
                self?.bar?.flash("Copied")
            },
            BarAction(title: "Ask Genesis to Prepare", symbol: "sparkles", shortcut: BarShortcut(key: "a", shift: true), section: "Genesis", keepsOpen: true) { [weak self] in
                self?.bar?.ask("Help me prepare for this, briefly: \(Self.details(e))")
            },
        ]
        if let join {
            actions.append(BarAction(title: "Copy Meeting Link", symbol: "link", shortcut: BarShortcut(key: "l", shift: true), keepsOpen: true) { [weak self] in
                barCopy(join.absoluteString)
                self?.bar?.flash("Copied link")
            })
        }
        return BarItem(id: "cal:\(e.calendarItemIdentifier):\(e.startDate.timeIntervalSince1970)", section: section, title: e.title ?? "Untitled",
                       subtitle: Self.when(e) + (join != nil ? " · Online" : e.location.map { $0.isEmpty ? "" : " · \($0)" } ?? ""),
                       kind: live ? "Now" : Self.until(e.startDate), icon: .dot(e.calendar.color ?? .systemRed), live: live, actions: actions, score: score)
    }

    private static func when(_ e: EKEvent) -> String {
        let cal = Calendar.current
        let day = cal.isDateInToday(e.startDate) ? "Today" : cal.isDateInTomorrow(e.startDate) ? "Tomorrow"
            : e.startDate.formatted(.dateTime.weekday(.wide))
        if e.isAllDay { return "\(day) · All day" }
        let t = { (d: Date) in d.formatted(date: .omitted, time: .shortened) }
        return "\(day) \(t(e.startDate))–\(t(e.endDate))"
    }

    private static func until(_ d: Date) -> String {
        let m = Int(d.timeIntervalSinceNow / 60)
        if m < 0 { return "" }
        if m < 60 { return "In \(max(m, 1)) min" }
        if m < 24 * 60 && Calendar.current.isDateInToday(d) { return "In \(m / 60) h" }
        return ""
    }

    private static func details(_ e: EKEvent) -> String {
        var s = "\(e.title ?? "Untitled"), \(when(e))"
        if let l = e.location, !l.isEmpty { s += ", \(l)" }
        if let link = meetingLink(e) { s += ", \(link.absoluteString)" }
        return s
    }

    /// A Zoom, Meet, Teams, Webex or Whereby link in the event's URL, place or notes.
    static func meetingLink(_ e: EKEvent) -> URL? {
        let text = [e.url?.absoluteString, e.location, e.notes].compactMap { $0 }.joined(separator: " ")
        guard let m = text.firstMatch(of: #/https?://[^\s<>"]*(zoom\.us|meet\.google\.com|teams\.microsoft\.com|teams\.live\.com|webex\.com|whereby\.com|facetime\.apple\.com)[^\s<>"]*/#) else { return nil }
        return URL(string: String(m.0))
    }

    private static func openCalendar(_ e: EKEvent? = nil) {
        if let e, let id = e.calendarItemExternalIdentifier?.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
           let url = URL(string: "ical://ekevent/\(id)?method=show&options=more"), NSWorkspace.shared.open(url) { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Calendar.app"))
    }

    // MARK: Adding an event

    /// "new event lunch with Sam tomorrow 1pm" → Lunch with Sam, tomorrow 13:00–14:00.
    private func newEvent(_ q: String) -> BarItem? {
        let lower = q.lowercased()
        guard let prefix = Self.newPrefixes.first(where: { lower.hasPrefix($0 + " ") }) else { return nil }
        let text = String(q.dropFirst(prefix.count + 1))
        guard let parsed = Self.parse(text) else { return nil }
        let (title, start, end, allDay) = parsed
        let t = { (d: Date) in d.formatted(date: .omitted, time: .shortened) }
        let day = Calendar.current.isDateInToday(start) ? "Today" : Calendar.current.isDateInTomorrow(start) ? "Tomorrow" : start.formatted(.dateTime.weekday(.wide).day().month())
        let when = allDay ? "\(day) · All day" : "\(day) \(t(start))–\(t(end))"
        return BarItem(id: "cal:new", section: "Calendar", title: "Add “\(title)”", subtitle: when, kind: "New Event", icon: .symbol("calendar.badge.plus", .red),
                       actions: [
                           BarAction(title: "Add to Calendar", symbol: "calendar.badge.plus", keepsOpen: true) { [weak self] in self?.add(title, start, end, allDay, open: false) },
                           BarAction(title: "Add and Open in Calendar", symbol: "calendar", shortcut: BarShortcut(key: "o")) { [weak self] in self?.add(title, start, end, allDay, open: true) },
                       ], score: 99)
    }

    /// The title is what's left once the date is taken out.
    static func parse(_ input: String) -> (String, Date, Date, Bool)? {
        // "for 30 minutes", "for 2 hours": how long, not part of the title.
        var text = input, length: TimeInterval = 0
        if let m = text.firstMatch(of: #/(?i)\s+for\s+(\d+(?:\.\d+)?)\s*(m|mins?|minutes?|h|hrs?|hours?)\b/#), let n = Double(m.1) {
            length = n * (m.2.lowercased().hasPrefix("m") ? 60 : 3600)
            text.removeSubrange(m.range)
        }
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue),
              let m = detector.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let start = m.date,
              let r = Range(m.range, in: text) else { return nil }
        var title = text.replacingCharacters(in: r, with: " ")
        title = title.replacingOccurrences(of: #"\s+(at|on|from|for|this|next)\s*$"#, with: "", options: [.regularExpression, .caseInsensitive])
        title = title.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        if title.isEmpty { title = "New Event" }
        title = title.prefix(1).uppercased() + title.dropFirst()
        // All day unless a time was typed ("1pm", "9:30", "noon"); "December 20" alone is a day.
        let typed = String(text[r]).lowercased()
        let allDay = typed.firstMatch(of: #/\d\s*(am|pm|a\.m\.|p\.m\.)|\d:\d\d|noon|midnight|\d\s*h\b/#) == nil
        let begin = allDay ? Calendar.current.startOfDay(for: start) : start
        let span = length > 0 ? length : m.duration
        let end = span > 0 ? begin.addingTimeInterval(span) : allDay ? Calendar.current.date(byAdding: .day, value: 1, to: begin)! : begin.addingTimeInterval(3600)
        return (title, begin, end, allDay)
    }

    private func add(_ title: String, _ start: Date, _ end: Date, _ allDay: Bool, open: Bool) {
        guard allowed else { askAccess(); return }
        guard let calendar = store.defaultCalendarForNewEvents else { bar?.flash("No calendar to add to"); return }
        let e = EKEvent(eventStore: store)
        e.title = title
        e.startDate = start
        e.endDate = end
        e.isAllDay = allDay
        e.calendar = calendar
        do {
            try store.save(e, span: .thisEvent)
            loaded = .distantPast
            if open { Self.openCalendar(e) } else {
                bar?.flash("Added to \(calendar.title)")
                bar?.query = ""
            }
        } catch {
            bar?.flash("Couldn't add it: \(error.localizedDescription)")
        }
    }
}
