import AppKit

/// Genesis's own things in the bar: the crew (run one, hand one a task with "name: task", stop them), routines,
/// reminders and follow-ups. Read from the data folder when the bar opens; changes go through the engine.
@MainActor
final class BarCrew: BarProvider {
    private let genesis: Genesis
    private let crew: EmployeeStore
    private let routines: RoutineStore
    private let dashboard: (DashboardView.Page?) -> Void
    private weak var bar: BarModel?
    private var reminders: [(id: String, at: Date, text: String)] = []
    private var followUps: [FollowUpItem] = []
    private var loaded = Date.distantPast

    init(genesis: Genesis, crew: EmployeeStore, bar: BarModel, dashboard: @escaping (DashboardView.Page?) -> Void) {
        self.genesis = genesis
        self.crew = crew
        self.bar = bar
        self.dashboard = dashboard
        routines = RoutineStore(dataDir: genesis.root.appendingPathComponent("data"))
    }

    /// At most every few seconds: the bar refreshes on every key press.
    private func load() {
        guard Date().timeIntervalSince(loaded) > 5 else { return }
        loaded = Date()
        crew.reload()
        routines.reload()
        followUps = FollowUpItem.load(root: genesis.root).filter(\.active)
        let url = genesis.root.appendingPathComponent("data/reminders.json")
        let list = (try? JSONSerialization.jsonObject(with: Data(contentsOf: url))) as? [[String: Any]] ?? []
        reminders = list.compactMap { r in
            guard r["done"] as? Bool != true, let id = r["id"] as? String, let at = (r["at"] as? String).flatMap({ Store.iso.date(from: $0) }) else { return nil }
            return (id, at, r["text"] as? String ?? "")
        }.sorted { $0.at < $1.at }
    }

    private func working(_ e: Employee) -> EmployeeRun? { crew.runs.first { $0.employeeId == e.id && $0.isActive } }

    // MARK: Results

    func suggestions() -> [BarItem] {
        load()
        var out = crew.employees.filter { working($0) != nil }.prefix(3).map { member($0, section: "Suggestions", score: 90) }
        // A reminder in the next two hours.
        if let r = reminders.first(where: { $0.at > Date() && $0.at < Date().addingTimeInterval(7200) }) { out.append(reminder(r, section: "Suggestions")) }
        return out
    }

    func items(for q: String) -> [BarItem] {
        load()
        var out: [BarItem] = []
        let lower = q.lowercased()

        // "logo designer: make a dark version" → hand it to them.
        if let colon = q.firstIndex(of: ":") {
            let who = String(q[..<colon]).trimmingCharacters(in: .whitespaces), task = String(q[q.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            if !who.isEmpty, let e = crew.employees.filter({ $0.isOn }).max(by: { barMatch(who, $0.name) < barMatch(who, $1.name) }), barMatch(who, e.name) >= 70 {
                out.append(BarItem(id: "crew:task:\(e.id)", section: "Genesis", title: task.isEmpty ? "Give \(e.name) a Task" : "Give \(e.name) This Task",
                                   subtitle: task.isEmpty ? "Type the task after the colon" : "“\(task)”", kind: "Crew", icon: .symbol(e.symbol, .purple),
                                   actions: [BarAction(title: "Hand It Over", symbol: "paperplane", keepsOpen: task.isEmpty) { [weak self] in
                                       guard !task.isEmpty else { self?.bar?.flash("Type the task first"); return }
                                       self?.genesis.runEmployee(e.id, task: task)
                                   }], score: 97))
                return out
            }
        }

        // Crew members.
        for e in crew.employees where e.isOn {
            let s = max(barMatch(q, e.name), barMatch(q, "crew") >= 90 ? 80 : 0)
            if s >= 55 { out.append(member(e, score: s)) }
        }
        if crew.runs.contains(where: \.isActive), max(barMatch(q, "Stop the Crew"), barMatch(q, "stop")) >= 75 {
            out.append(BarItem(id: "crew:stop", section: "Genesis", title: "Stop the Crew", subtitle: "Everyone working stops", kind: "Crew", icon: .symbol("stop.fill", .red),
                               actions: [BarAction(title: "Stop the Crew", symbol: "stop.circle", destructive: true) { [weak self] in self?.genesis.stopCrew() }], score: 90))
        }

        // Routines.
        let wantsRoutines = barMatch(lower, "routines") >= 75
        for r in routines.routines where r.status == "saved" {
            let s = wantsRoutines ? 80 : barMatch(q, r.title)
            guard s >= 55 else { continue }
            out.append(BarItem(id: "routine:\(r.id)", section: "Genesis", title: r.title, subtitle: r.inputs.isEmpty ? "\(r.steps.count) steps" : "Needs: " + r.inputs.map(\.name).joined(separator: ", "),
                               kind: "Routine", icon: .symbol("list.bullet.rectangle", .teal),
                               actions: [
                                   BarAction(title: "Run Routine", symbol: "play.fill", keepsOpen: true) { [weak self] in self?.bar?.ask("Do my “\(r.title)” routine.") },
                                   BarAction(title: "Open on Crew Page", symbol: "person.3", shortcut: BarShortcut(key: "o")) { [weak self] in self?.dashboard(.employees) },
                               ], score: s))
        }

        if wantsRoutines && !routines.routines.contains(where: { $0.status == "saved" }) {
            out.append(BarItem(id: "routine:none", section: "Genesis", title: "No Routines Yet", subtitle: "Say “watch me” and show Genesis how you do something",
                               kind: "Routine", icon: .symbol("list.bullet.rectangle", .teal),
                               actions: [BarAction(title: "Open Crew Page", symbol: "person.3") { [weak self] in self?.dashboard(.employees) }], score: 80))
        }

        // Reminders.
        let wantsReminders = max(barMatch(lower, "reminders"), barMatch(lower, "remind")) >= 75 && !lower.contains(" ")
        for r in reminders where r.at > Date().addingTimeInterval(-600) {
            if wantsReminders || barMatch(q, r.text) >= 55 { out.append(reminder(r)) }
        }

        // Follow-ups.
        let wantsFollowUps = max(barMatch(lower, "follow-ups"), barMatch(lower, "follow ups"), barMatch(lower, "followups")) >= 75
        for f in followUps where wantsFollowUps || barMatch(q, f.promise) >= 55 {
            out.append(BarItem(id: "followup:\(f.id)", section: "Genesis", title: f.promise, subtitle: f.lastState ?? f.watching, kind: "Follow-up",
                               icon: .symbol("arrow.uturn.forward", .orange), live: true,
                               actions: [
                                   BarAction(title: "Open on Home", symbol: "house") { [weak self] in self?.dashboard(.home) },
                                   BarAction(title: "Stop Following Up", symbol: "xmark.circle", destructive: true) { [weak self] in self?.genesis.cancelFollowUp(f.id) },
                               ], score: 70))
        }
        return out
    }

    private func member(_ e: Employee, section: String = "Genesis", score: Double) -> BarItem {
        let run = working(e)
        let last = crew.runs.first { $0.employeeId == e.id && !$0.isActive }
        var actions = [
            BarAction(title: run == nil ? "Run Now" : "Open on Crew Page", symbol: run == nil ? "play.fill" : "person.3") { [weak self] in
                if run == nil { self?.genesis.runEmployee(e.id, task: "") } else { self?.dashboard(.employees) }
            },
            BarAction(title: "Give a Task…", symbol: "text.bubble", shortcut: BarShortcut(key: "t"), keepsOpen: true) { [weak self] in self?.bar?.query = "\(e.name): " },
        ]
        if run == nil { actions.append(BarAction(title: "Open on Crew Page", symbol: "person.3", shortcut: BarShortcut(key: "o")) { [weak self] in self?.dashboard(.employees) }) }
        if let last, let summary = last.summary, !summary.isEmpty {
            actions.append(BarAction(title: "Copy Last Report", symbol: "doc.on.doc", shortcut: BarShortcut(key: "c", shift: true), keepsOpen: true) { [weak self] in
                barCopy(last.report ?? summary)
                self?.bar?.flash("Copied \(e.name)'s report")
            })
        }
        let subtitle = run.map { ($0.status == "running" ? "Working on " : "Up next: ") + ($0.isScheduled ? "its usual job" : $0.task) } ?? last?.summary ?? e.role
        return BarItem(id: "crew:\(e.id)", section: section, title: e.name, subtitle: subtitle, kind: run == nil ? "Crew" : "Working",
                       icon: .symbol(e.symbol, .purple), live: run != nil, actions: actions, score: score)
    }

    private func reminder(_ r: (id: String, at: Date, text: String), section: String = "Genesis") -> BarItem {
        let day = Calendar.current.isDateInToday(r.at) ? "Today" : Calendar.current.isDateInTomorrow(r.at) ? "Tomorrow" : r.at.formatted(.dateTime.weekday(.wide).day().month())
        return BarItem(id: "reminder:\(r.id)", section: section, title: r.text.prefix(1).uppercased() + r.text.dropFirst(),
                       subtitle: "\(day) \(r.at.formatted(date: .omitted, time: .shortened))", kind: "Reminder", icon: .symbol("bell.fill", .orange),
                       actions: [
                           BarAction(title: "Copy", symbol: "doc.on.doc", keepsOpen: true) { [weak self] in barCopy(r.text); self?.bar?.flash("Copied") },
                           BarAction(title: "Cancel Reminder", symbol: "bell.slash", shortcut: BarShortcut(key: "⌫"), destructive: true) { [weak self] in
                               self?.genesis.cancelReminder(r.id)
                               self?.loaded = .distantPast
                           },
                       ], score: 75)
    }
}
