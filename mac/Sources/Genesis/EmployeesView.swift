import SwiftUI
import Observation

// MARK: - Data (written by the engine: src/employees.ts)

struct EmployeeSchedule: Codable, Hashable {
    var kind: String // manual | daily | weekly | every
    var time: String?
    /// Several times a day (the first is the one the editor's time picker changes).
    var times: [String]?
    var days: [String]?
    var minutes: Int?

    var label: String {
        switch kind {
        case "daily": "Every day at \(at)"
        case "weekly": "\((days ?? []).map { String($0.prefix(3)).capitalized }.joined(separator: ", ")) at \(at)"
        case "every":
            (minutes ?? 60) % 60 == 0 ? "Every \((minutes ?? 60) / 60 == 1 ? "hour" : "\((minutes ?? 60) / 60) hours")" : "Every \(minutes ?? 60) min"
        default: "On request"
        }
    }

    private var at: String { (times?.isEmpty == false ? times! : [time ?? "08:00"]).joined(separator: " and ") }
}

struct EmployeeLimits: Codable, Hashable {
    var maxTurns: Int?
    var maxMinutes: Int?
    var runsPerDay: Int?
}

struct Employee: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var role: String
    var icon: String?
    var instructions: String
    var model: String?
    var capabilities: [String]
    var schedule: EmployeeSchedule?
    var notify: String?
    var limits: EmployeeLimits?
    /// Its own permissions over Settings → Crew permissions ("allow", "ask", "never"); deleting and paying always ask.
    var permissions: [String: String]?
    /// How it browses: "own" (its own background browser) or "screen" (your Chrome on screen, in chromeProfile).
    var browsing: String?
    /// Your Chrome profile's folder ("Profile 16") for screen browsing.
    var chromeProfile: String?
    /// Places checked every run (sites, feeds, searches).
    var sources: [String]?
    var enabled: Bool?
    var created: String

    var isOn: Bool { enabled ?? true }
    /// The inbox and systems watchers Genesis had before employees: their own code, shown here with an on/off switch.
    var isBuiltIn: Bool { id.hasPrefix("builtin-") }
    var symbol: String { icon ?? "person.crop.circle" }
    var modelName: String { EmployeeStore.modelName(model) }
}

struct EmployeeRun: Decodable, Identifiable, Hashable {
    struct Proposal: Decodable, Hashable, Identifiable {
        let id: String
        let tool: String
        let detail: String
        /// The plain yes/no question ("Send this email to sam@example.com?"); older requests don't have one.
        let question: String?
        let status: String
        let result: String?
    }
    struct Tokens: Decodable, Hashable {
        let input: Int
        let output: Int
    }

    let id: String
    let employeeId: String
    let employee: String
    let task: String
    let trigger: String
    let status: String
    let queuedAt: String
    let startedAt: String?
    let endedAt: String?
    let summary: String?
    /// "Waiting to use the screen: <owner> is at the Mac" while a member waits for the screen.
    let screenWaiting: String?
    let needsOwner: Bool?
    let report: String?
    let tools: [String]
    let denied: [String]
    let proposals: [Proposal]
    let model: String?
    let turns: Int?
    let costUsd: Double?
    let tokens: Tokens?
    let error: String?
    let note: String? // e.g. "the cause is fixed since", added after the run
    let projectId: String?

    var date: Date { Store.iso.date(from: queuedAt) ?? .distantPast }
    var isScheduled: Bool { task.hasPrefix("It's time for your scheduled run.") }
    var isActive: Bool { status == "queued" || status == "running" }
    var seconds: Double? {
        guard let s = startedAt.flatMap(Store.iso.date(from:)), let e = endedAt.flatMap(Store.iso.date(from:)) else { return nil }
        return e.timeIntervalSince(s)
    }
}

/// Employees and their runs, read from data/employees.json and data/employees/<id>/runs/*.json.
@MainActor @Observable
final class EmployeeStore {
    private(set) var employees: [Employee] = [] // yours (data/employees.json)
    private(set) var builtIns: [Employee] = []
    /// Everyone on the page: yours, then the built-in watchers.
    var all: [Employee] { employees + builtIns }
    private(set) var runs: [EmployeeRun] = [] // newest first, everyone's
    private let file: URL
    /// The Genesis folder (data/..), for the settings the editor shows.
    var root: URL { file.deletingLastPathComponent().deletingLastPathComponent() }
    private let dir: URL
    private let builtInsFile: URL

    /// The built-in watchers (src/inbox.ts, src/watch.ts; their switches in data/builtins.json).
    static let builtInDefinitions: [Employee] = [
        Employee(id: "builtin-inbox", name: "Inbox watcher", role: "Looks at new mail through the day and tells you only about what needs you.",
                 icon: "envelope.badge",
                 instructions: "Every 30 minutes between 7:00 and 23:00, a quick look at new unread mail (not promotions, social or updates). A real person waiting on you, or something time-sensitive, gets told once: out loud at the Mac, on Telegram when you're away.",
                 model: "claude-haiku-5-5", capabilities: ["gmail"], schedule: EmployeeSchedule(kind: "every", minutes: 30), notify: "important",
                 limits: nil, enabled: true, created: ""),
        Employee(id: "builtin-systems", name: "Systems watcher", role: "Keeps an eye on the systems you add in Settings.",
                 icon: "server.rack",
                 instructions: "Plain checks (no AI) of the systems you add in Settings. Fixes only happen after your yes.",
                 model: "none", capabilities: ["system"], schedule: EmployeeSchedule(kind: "every", minutes: 10), notify: "important",
                 limits: nil, enabled: true, created: ""),
    ]

    /// Capability groups, as the engine defines them (src/employees.ts CAPABILITIES).
    static let capabilities: [(id: String, label: String, icon: String)] = [
        ("web", "Search and read the web", "globe"),
        ("gmail", "Read your email", "envelope"),
        ("calendar", "Read your calendar", "calendar"),
        ("drive", "Read your Google Drive", "folder"),
        ("files", "Read files on this Mac", "doc.text"),
        ("system", "Check your systems", "server.rack"),
        ("docs", "Save reports as Google Docs (private)", "doc.richtext"),
        ("make", "Create and edit files in its project folder", "folder.badge.plus"),
        ("apps", "Open apps", "macwindow"),
        ("browser", "Use its own web browser (in the background)", "safari"),
        ("screen", "Use apps on the screen (while you're away)", "cursorarrow.click.2"),
        ("resume", "Know your resume (from the Career page)", "person.text.rectangle"),
        ("ledger", "Keep a record of what it has seen and done", "checklist"),
        ("companies", "Research companies for your job search", "building.2"),
        ("about", "Suggest things for your map (About you)", "person.crop.circle.badge.plus"),
    ]

    nonisolated static func modelName(_ id: String?) -> String {
        if id == "none" { return "No AI: plain checks" }
        let id = id ?? "claude-haiku-5-5"
        if id.contains("haiku") { return "Haiku (fast, light)" }
        if id.contains("sonnet") { return "Sonnet (balanced)" }
        if id.contains("opus") { return "Opus (deepest, heaviest)" }
        return id
    }

    init(dataDir: URL) {
        file = dataDir.appendingPathComponent("employees.json")
        dir = dataDir.appendingPathComponent("employees")
        builtInsFile = dataDir.appendingPathComponent("builtins.json")
        reload()
    }

    func reload() {
        let found = (try? JSONDecoder().decode([Employee].self, from: Data(contentsOf: file))) ?? []
        if found != employees { employees = found }
        let switches = (try? JSONSerialization.jsonObject(with: Data(contentsOf: builtInsFile))) as? [String: [String: Any]] ?? [:]
        let watched = WatchSettings.load(root: file.deletingLastPathComponent().deletingLastPathComponent())
        let built = Self.builtInDefinitions.map { b -> Employee in
            var e = b
            e.enabled = switches[String(b.id.dropFirst("builtin-".count))]?["enabled"] as? Bool ?? true
            if b.id == "builtin-systems" {
                // What it watches is whatever's set in Settings → Systems to watch.
                let what = watched.described
                e.role = what.isEmpty ? "Watches the systems you add in Settings (servers, websites, GitHub)." : "Keeps an eye on \(what)."
                e.instructions = what.isEmpty
                    ? "Nothing to watch yet: add servers, websites or GitHub in Settings › Systems to watch."
                    : "Every \(watched.everyMinutes) minutes, plain checks (no AI) of \(what). It tells you when something breaks or comes back, and offers a fix when there is one (restart unhealthy containers, re-run CI, or an add-on's own fix). Fixes only happen after your yes."
                e.schedule = EmployeeSchedule(kind: "every", minutes: watched.everyMinutes)
            }
            return e
        }
        if built != builtIns { builtIns = built }
        var all: [EmployeeRun] = []
        let fm = FileManager.default
        for id in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] {
            let runsDir = dir.appendingPathComponent(id).appendingPathComponent("runs")
            let names = ((try? fm.contentsOfDirectory(atPath: runsDir.path)) ?? []).filter { $0.hasSuffix(".json") }.sorted(by: >).prefix(100)
            for name in names {
                if let run = try? JSONDecoder().decode(EmployeeRun.self, from: Data(contentsOf: runsDir.appendingPathComponent(name))) {
                    all.append(run)
                }
            }
        }
        all.sort { $0.queuedAt > $1.queuedAt }
        if all != runs { runs = all }
    }

    /// A member's "how you like it" rules (data/employees/<id>/playbook.json, kept by the engine's src/playbook.ts).
    func playbook(_ id: Employee.ID) -> [PlaybookRule] {
        let url = file.deletingLastPathComponent().appendingPathComponent("employees/\(id)/playbook.json")
        struct File: Decodable { let rules: [PlaybookRule] }
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode(File.self, from: data))?.rules ?? []
    }

    // MARK: Writing (the engine re-reads employees.json on every schedule check)

    /// Save a new or edited employee; returns its id.
    @discardableResult
    func save(_ employee: Employee, isNew: Bool) -> Employee.ID {
        reload()
        var e = employee
        var list = employees
        if isNew {
            e.id = uniqueID(for: e.name, in: list)
            e.created = Store.iso.string(from: Date())
            list.append(e)
        } else if let i = list.firstIndex(where: { $0.id == e.id }) {
            list[i] = e
        }
        write(list)
        return e.id
    }

    func setEnabled(_ id: Employee.ID, _ on: Bool) {
        if id.hasPrefix("builtin-") {
            // data/builtins.json: {"inbox": {"enabled": false}, …}; the engine checks it before each look.
            var switches = (try? JSONSerialization.jsonObject(with: Data(contentsOf: builtInsFile))) as? [String: Any] ?? [:]
            switches[String(id.dropFirst("builtin-".count))] = ["enabled": on]
            if let data = try? JSONSerialization.data(withJSONObject: switches, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: builtInsFile, options: .atomic)
            }
            reload()
            return
        }
        reload()
        var list = employees
        guard let i = list.firstIndex(where: { $0.id == id }) else { return }
        list[i].enabled = on
        write(list)
    }

    /// Remove the employee, its notes and its work history.
    func delete(_ id: Employee.ID) {
        reload()
        write(employees.filter { $0.id != id })
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(id))
        reload()
    }

    private func write(_ list: [Employee]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(list) else { return }
        try? (data + Data("\n".utf8)).write(to: file, options: .atomic)
        reload()
    }

    /// Same shape as the engine's ids: "research-analyst", then "research-analyst-ab12" if taken.
    private func uniqueID(for name: String, in list: [Employee]) -> String {
        let base = String(name.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" })
            .split(separator: "-").joined(separator: "-").prefix(32)
        let slug = base.isEmpty ? "employee" : String(base)
        var id = slug
        while list.contains(where: { $0.id == id }) { id = "\(slug)-\(UUID().uuidString.prefix(4).lowercased())" }
        return id
    }

    func runs(of id: String) -> [EmployeeRun] { runs.filter { $0.employeeId == id } }
    func active(_ id: String) -> EmployeeRun? { runs.first { $0.employeeId == id && $0.isActive } }
    var pendingApprovals: Int { runs.reduce(0) { $0 + $1.proposals.filter { $0.status == "pending" }.count } }
    /// Requests waiting for a yes (or being carried out right now), newest first.
    func waiting(for id: Employee.ID? = nil) -> [(run: EmployeeRun, proposal: EmployeeRun.Proposal)] {
        runs.filter { id == nil || $0.employeeId == id }
            .flatMap { run in run.proposals.filter { $0.status == "pending" || $0.status == "approved" }.map { (run, $0) } }
    }
}

// MARK: - Page

struct EmployeesPage: View {
    let model: Genesis
    let store: EmployeeStore
    let projects: ProjectStore
    @Bindable var nav: DashboardNav
    @State private var goal = ""

    /// Where a member stands: working, waiting for you (a yes, an answer, a hand-off to check), or idle.
    private func status(_ e: Employee) -> (mood: CrewDots.Mood, line: String, project: String?) {
        if let w = store.waiting(for: e.id).first(where: { $0.proposal.status == "pending" }) {
            return (.waiting, "Waiting for your yes: \(w.proposal.question ?? w.proposal.detail)", nil)
        }
        for p in projects.projects where p.status == "waiting" {
            if let s = p.steps.first(where: { $0.memberId == e.id && ($0.status == "question" || $0.status == "review") }) {
                return (.waiting, s.status == "question" ? "Has a question for you (\(p.title))" : "Handed off: check it (\(p.title))", p.id)
            }
        }
        if let a = store.active(e.id), let w = a.screenWaiting {
            return (.working, w, a.projectId)
        }
        if let a = store.active(e.id) {
            let what = a.projectId.flatMap { id in projects.projects.first { $0.id == id }?.title } ?? a.task.components(separatedBy: "\n").first ?? ""
            return (.working, a.status == "running" ? "Working on \(what)" : "Up next: \(what)", a.projectId)
        }
        return (.idle, "Idle", nil)
    }

    var body: some View {
        Group {
            if let rid = nav.routine {
                if let r = model.routineStore.routine(rid) {
                    RoutineEditor(model: model, routine: r) { withAnimation(.easeOut(duration: 0.18)) { nav.routine = nil } }
                        .id(rid)
                } else {
                    VStack(alignment: .leading, spacing: 14) {
                        Button { nav.routine = nil } label: { Label("Crew", systemImage: "chevron.left").foregroundStyle(Theme.muted) }.buttonStyle(.plain)
                        HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Writing up what you showed…").font(.system(size: 15)) }
                    }
                    .padding(28).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            } else if let editing = nav.editing {
                EmployeeEditor(store: store, original: store.employees.first { $0.id == editing },
                               template: nav.template.flatMap { t in EmployeeEditor.templates.first { $0.title == t }?.employee }, done: { id in
                    withAnimation(.easeOut(duration: 0.18)) { nav.editing = nil; nav.editorSection = nil; nav.template = nil; nav.employee = id }
                }, section: nav.editorSection)
                .id("\(editing)-\(nav.template ?? "")")
            } else if let id = nav.employee, let employee = store.all.first(where: { $0.id == id }) {
                EmployeeDetail(model: model, store: store, employee: employee, openRun: nav.run, edit: { nav.editing = employee.id }) {
                    withAnimation(.easeOut(duration: 0.18)) { nav.employee = nil; nav.run = nil }
                }
            } else {
                list
            }
        }
        .onAppear { store.reload(); projects.reload() }
        .onChange(of: model.employeeRevision) { store.reload() }
        .onChange(of: model.projectRevision) { projects.reload() }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .bottom) {
                PageHeader(title: "Crew",
                           subtitle: "AI helpers that work in the background. Give them a goal, or a member a job; anything in your name waits for your yes.")
                Spacer()
                Menu {
                    ForEach(EmployeeEditor.templates, id: \.title) { t in
                        Button(t.title) { withAnimation(.easeOut(duration: 0.18)) { nav.template = t.title; nav.editing = "new" } }
                    }
                    Divider()
                    Button("Start from scratch") { withAnimation(.easeOut(duration: 0.18)) { nav.template = nil; nav.editing = "new" } }
                } label: {
                    Label("Add member", systemImage: "plus").font(.system(size: 13, weight: .semibold)).foregroundStyle(.black)
                        .padding(.horizontal, 16).padding(.vertical, 8).background(.white, in: Capsule())
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Add member")
            }
            // Give the crew a goal: Genesis plans it on the Projects page (nothing runs until it's approved).
            HStack(spacing: 10) {
                Image(systemName: "sparkles").foregroundStyle(Theme.muted)
                TextField("Give the crew a goal, e.g. “a logo, a landing page and a backend for my bakery”", text: $goal)
                    .textFieldStyle(.plain).font(.system(size: 14.5))
                    .onSubmit(planGoal)
                    .accessibilityLabel("Crew goal")
                RoundButton(title: "Plan it") { planGoal() }
            }
            .padding(.leading, 16).padding(.trailing, 6).padding(.vertical, 6)
            .background(Theme.card, in: Capsule())
            if store.employees.isEmpty {
                // The built-in watchers are always there; this is about the ones you make.
                Label("Your crew is empty. Start with New crew member: give one a role and a schedule, and it'll get on with it.",
                      systemImage: "person.badge.plus")
                    .font(.system(size: 14)).foregroundStyle(Theme.muted)
            }
            if !store.all.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Approvals(model: model, items: store.waiting())
                        OffersSection(model: model, dataDir: model.dataFolder)
                        RoutinesSection(model: model, store: model.routineStore) { id in
                            withAnimation(.easeOut(duration: 0.18)) { nav.routine = id }
                        }
                        // Stop the Crew: whenever anyone is working or waiting their turn (also in the menu bar, by voice and /stop).
                        if store.runs.contains(where: { $0.isActive }) || !model.crewNote.isEmpty {
                            HStack(spacing: 12) {
                                if store.runs.contains(where: { $0.isActive }) {
                                    RoundButton(title: "Stop the crew", filled: false, icon: "stop.fill") { model.stopCrew() }
                                        .help("Stops everything the crew is doing now and clears the queue. Projects wait with Try again.")
                                }
                                if !model.crewNote.isEmpty {
                                    Text(model.crewNote).font(.system(size: 13)).foregroundStyle(Theme.muted)
                                        .task(id: model.crewNote) {
                                            try? await Task.sleep(for: .seconds(8))
                                            if model.crewNote != "Stopping the crew…" { model.crewNote = "" }
                                        }
                                }
                            }
                        }
                        CrewAtWork(items: store.employees.compactMap { e in
                            let s = status(e)
                            return s.mood == .idle ? nil : CrewAtWork.Item(id: e.id, name: e.name, mood: s.mood, line: s.line)
                        }) { id in
                            let s = store.employees.first { $0.id == id }.map(status)
                            withAnimation(.easeOut(duration: 0.18)) {
                                if let p = s?.project { nav.project = p; nav.page = .projects } else { nav.employee = id }
                            }
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 14)], spacing: 14) {
                            ForEach(store.all) { e in
                                let s = e.isBuiltIn ? nil : status(e)
                                EmployeeCard(employee: e, active: store.active(e.id), last: store.runs(of: e.id).first { !$0.isActive },
                                             mood: s?.mood, statusLine: s?.line) {
                                    withAnimation(.easeOut(duration: 0.18)) { nav.employee = e.id }
                                }
                            }
                        }
                        if !store.runs.isEmpty {
                            Text("Recent work").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted)
                                .padding(.top, 16).padding(.leading, 4)
                            RunList(runs: Array(store.runs.prefix(30)), showEmployee: true)
                        }
                    }
                    .padding(.bottom, 30)
                }
                .scrollIndicators(.never)
            }
        }
        .padding(.horizontal, 34)
        .padding(.top, 30)
    }

    private func planGoal() {
        let g = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard g.count >= 5 else { return }
        model.planProject(g)
        goal = ""
        withAnimation(.easeOut(duration: 0.18)) {
            nav.planning = true
            nav.project = nil
            nav.page = .projects
        }
    }
}

private struct EmployeeCard: View {
    let employee: Employee
    let active: EmployeeRun?
    let last: EmployeeRun?
    /// Your own members: idle, working or waiting for you (nil for the built-in watchers).
    var mood: CrewDots.Mood? = nil
    var statusLine: String? = nil
    let open: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    if let mood, mood != .idle {
                        CrewDots(mood: mood, size: 40, seed: employee.id)
                    } else {
                        Image(systemName: employee.symbol).font(.system(size: 18))
                            .frame(width: 40, height: 40)
                            .background(.white.opacity(0.08), in: Circle())
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(employee.name).font(.system(size: 16, weight: .semibold))
                        Text(employee.schedule?.label ?? "On request").font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    if employee.isBuiltIn {
                        Text("Built in").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.muted)
                            .padding(.horizontal, 9).padding(.vertical, 4).background(.white.opacity(0.06), in: Capsule())
                    }
                    if !employee.isOn {
                        Text("Paused").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.muted)
                            .padding(.horizontal, 9).padding(.vertical, 4).background(.white.opacity(0.06), in: Capsule())
                    }
                }
                Text(employee.role).font(.system(size: 14)).foregroundStyle(Theme.muted).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Divider().overlay(.white.opacity(0.06))
                if let mood, let statusLine, mood == .waiting {
                    HStack(spacing: 8) {
                        Circle().fill(.yellow).frame(width: 7, height: 7)
                        Text(statusLine).font(.system(size: 13)).foregroundStyle(.yellow).lineLimit(2)
                    }
                } else if let mood, let statusLine, mood == .working {
                    HStack(spacing: 8) {
                        Circle().fill(.blue).frame(width: 7, height: 7)
                        Text(statusLine).font(.system(size: 13)).lineLimit(2)
                    }
                } else if let active {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.mini)
                        Text(active.status == "running" ? "Working on it…" : "Waiting its turn…").font(.system(size: 13))
                    }
                } else if let last {
                    HStack(alignment: .top, spacing: 8) {
                        StatusIcon(status: last.status)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(last.summary ?? "").font(.system(size: 13)).lineLimit(2)
                            if let note = last.note { RunNote(text: note, size: 12) }
                        }
                        Spacer(minLength: 6)
                        Text(last.date.formatted(.relative(presentation: .named))).font(.system(size: 12)).foregroundStyle(Theme.faint)
                    }
                } else {
                    Text(mood == nil ? "Hasn't worked yet" : "Idle: hasn't worked yet").font(.system(size: 13)).foregroundStyle(Theme.faint)
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading) // same height as its row-mate
            .background(hover ? Theme.cardHover : Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open \(employee.name)")
        .onHover { hover = $0 }
    }
}

// MARK: - One employee

private struct EmployeeDetail: View {
    let model: Genesis
    let store: EmployeeStore
    let employee: Employee
    let openRun: String?
    let edit: () -> Void
    let back: () -> Void
    @State private var task = ""
    @State private var sent = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Button(action: back) {
                    Label("Crew", systemImage: "chevron.left").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.muted)
                }
                .buttonStyle(.plain)
                .padding(.top, 8)

                HStack(alignment: .center, spacing: 16) {
                    Image(systemName: employee.symbol).font(.system(size: 26))
                        .frame(width: 60, height: 60).background(.white.opacity(0.08), in: Circle())
                    VStack(alignment: .leading, spacing: 6) {
                        Text(employee.name).font(.system(size: 34, weight: .semibold)).tracking(-0.6)
                        Text(employee.role).font(.system(size: 15)).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    Toggle(isOn: Binding(get: { employee.isOn }, set: { store.setEnabled(employee.id, $0) })) {
                        Text(employee.isOn ? "Working" : "Paused").font(.system(size: 13, weight: .medium))
                    }
                    .toggleStyle(.switch).controlSize(.small)
                    .accessibilityLabel("Working")
                    if !employee.isBuiltIn {
                        RoundButton(title: "Edit", filled: false, icon: "pencil", action: edit)
                    }
                }

                if !employee.isBuiltIn {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        TextField("Give \(employee.name) a task, or leave empty for its usual job", text: $task)
                            .textFieldStyle(.plain).font(.system(size: 15))
                            .padding(.horizontal, 16).padding(.vertical, 11)
                            .background(Theme.card, in: Capsule())
                            .onSubmit(runNow)
                        RoundButton(title: "Run now", icon: "play.fill", action: runNow)
                    }
                    if let active = store.active(employee.id) {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.mini)
                            Text(active.status == "running" ? "Working on it…" : "Waiting its turn…").font(.system(size: 13)).foregroundStyle(Theme.muted)
                        }
                    } else if sent {
                        Text("Sent. It'll show up under Work.").font(.system(size: 13)).foregroundStyle(Theme.muted)
                    }
                }
                }

                Approvals(model: model, items: store.waiting(for: employee.id))

                if !employee.isBuiltIn {
                    PlaybookCard(model: model, store: store, employee: employee)
                }

                // Its own browser: open it visibly to sign it into the sites it needs (it stays signed in for its tasks).
                if employee.capabilities.contains("browser") {
                    HStack(spacing: 14) {
                        Image(systemName: "safari").font(.system(size: 18)).foregroundStyle(Theme.muted)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Its own browser").font(.system(size: 15, weight: .semibold))
                            Text(model.crewNote.isEmpty ? "Works in the background, separate from yours. Open it to sign it into the sites it needs; it stays signed in." : model.crewNote)
                                .font(.system(size: 12.5)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 12)
                        RoundButton(title: "Show browser", filled: false, icon: "macwindow") { model.showBrowser(employee.id) }
                    }
                    .padding(18)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                if employee.browsing == "screen" {
                    HStack(spacing: 14) {
                        Image(systemName: "globe").font(.system(size: 18)).foregroundStyle(Theme.muted)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Your Chrome, on screen").font(.system(size: 15, weight: .semibold))
                            Text("Opens its own windows in your “\(ChromeProfiles.name(employee.chromeProfile) ?? employee.chromeProfile ?? "?")” profile, signed in where you are, only while you're away from the Mac.")
                                .font(.system(size: 12.5)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(18)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }

                HStack(alignment: .top, spacing: 14) {
                    fact("When", employee.schedule?.label ?? "On request", "clock")
                    fact("Thinks with", employee.modelName, "cpu")
                    fact("Tells you", notifyLabel, "bell")
                    fact("Limits", employee.isBuiltIn ? "Its own: doesn't count towards the crew's" : "\(employee.limits?.runsPerDay ?? 6) runs a day, \(employee.limits?.maxMinutes ?? 10) min each", "gauge.with.dots.needle.33percent")
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("Can use").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted)
                    HStack(spacing: 8) {
                        let caps = EmployeeStore.capabilities.filter { employee.capabilities.contains($0.id) }
                        if caps.isEmpty { Text("Nothing but its own notes").font(.system(size: 13)).foregroundStyle(Theme.faint) }
                        ForEach(caps, id: \.id) { cap in
                            Label(cap.label, systemImage: cap.icon).font(.system(size: 12.5, weight: .medium))
                                .padding(.horizontal, 11).padding(.vertical, 6).background(.white.opacity(0.06), in: Capsule())
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text(employee.isBuiltIn ? "What it does" : "Instructions").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted)
                    Text(employee.instructions.isEmpty ? "None" : employee.instructions)
                        .font(.system(size: 14.5)).lineSpacing(3).textSelection(.enabled)
                        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("Work").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted)
                    let runs = store.runs(of: employee.id)
                    if runs.isEmpty {
                        Text("Nothing yet.").font(.system(size: 14)).foregroundStyle(Theme.faint)
                    } else {
                        RunList(runs: runs, showEmployee: false, initiallyOpen: openRun)
                    }
                }
            }
            .padding(.horizontal, 34)
            .padding(.top, 30)
            .padding(.bottom, 30)
        }
        .scrollIndicators(.never)
    }

    private func runNow() {
        model.runEmployee(employee.id, task: task)
        task = ""
        sent = true
    }

    private var notifyLabel: String {
        switch employee.notify {
        case "always": "After every run"
        case "never": "Never (check here)"
        default: "When it needs you"
        }
    }

    private func fact(_ title: String, _ value: String, _ icon: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted)
            Text(value).font(.system(size: 14, weight: .medium)).lineLimit(2)
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 84, alignment: .topLeading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

// MARK: - Runs

struct RunList: View {
    let runs: [EmployeeRun]
    let showEmployee: Bool
    var initiallyOpen: String? = nil
    @State private var open: String?

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(runs) { run in
                RunRow(run: run, showEmployee: showEmployee, expanded: open == run.id) {
                    withAnimation(.easeOut(duration: 0.18)) { open = open == run.id ? nil : run.id }
                }
            }
        }
        .onAppear { if let initiallyOpen { open = initiallyOpen } }
    }
}

private struct StatusIcon: View {
    let status: String
    var body: some View {
        Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(color).frame(width: 16)
    }
    private var symbol: String {
        switch status {
        case "queued": "clock"
        case "running": "ellipsis.circle"
        case "done": "checkmark.circle"
        case "needs_approval": "hand.raised"
        case "interrupted": "pause.circle"
        case "over_budget": "gauge.with.dots.needle.100percent"
        default: "exclamationmark.triangle"
        }
    }
    private var color: Color {
        switch status {
        case "done": .green
        case "needs_approval": .yellow
        case "failed": .orange
        default: Theme.muted
        }
    }
}

/// A note added to a run afterwards (e.g. that what stopped it is fixed since).
private struct RunNote: View {
    let text: String
    let size: CGFloat

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: "checkmark.circle").foregroundStyle(.green)
            Text(text).foregroundStyle(Theme.muted)
        }
        .font(.system(size: size))
    }
}

private struct RunRow: View {
    let run: EmployeeRun
    let showEmployee: Bool
    let expanded: Bool
    let toggle: () -> Void
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button(action: toggle) {
                HStack(alignment: .top, spacing: 14) {
                    StatusIcon(status: run.status).padding(.top, 2)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(title).font(.system(size: 15, weight: .semibold)).lineLimit(expanded ? nil : 1)
                        if let summary = run.summary, !expanded {
                            Text(summary).font(.system(size: 14)).foregroundStyle(Theme.muted).lineLimit(2)
                        }
                        if let note = run.note { RunNote(text: note, size: 13) }
                    }
                    Spacer(minLength: 12)
                    VStack(alignment: .trailing, spacing: 6) {
                        Text(run.date.formatted(date: .abbreviated, time: .shortened)).font(.system(size: 12)).foregroundStyle(Theme.faint)
                        Text(triggerLabel).font(.system(size: 12)).foregroundStyle(Theme.faint)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                VStack(alignment: .leading, spacing: 14) {
                    if let report = run.report, !report.isEmpty {
                        MarkdownBlock(markdown: report)
                    } else if let summary = run.summary {
                        Text(summary).font(.system(size: 14))
                    }
                    if !run.proposals.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Asked for your yes").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted)
                            ForEach(run.proposals) { p in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Image(systemName: p.status == "done" ? "checkmark.circle" : p.status == "declined" ? "xmark.circle" : p.status == "failed" ? "exclamationmark.triangle" : "hand.raised")
                                        .foregroundStyle(p.status == "done" ? .green : p.status == "pending" ? .yellow : Theme.muted)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(p.detail).font(.system(size: 13.5))
                                        if let result = p.result { Text(result).font(.system(size: 12.5)).foregroundStyle(Theme.muted) }
                                    }
                                }
                            }
                        }
                    }
                    if !run.denied.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Stopped from doing").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted)
                            ForEach(run.denied, id: \.self) { Text($0).font(.system(size: 12.5, design: .monospaced)).foregroundStyle(Theme.muted) }
                        }
                    }
                    if !run.tools.isEmpty {
                        FlowChips(items: run.tools.map { String($0.split(separator: ":").first ?? "").replacingOccurrences(of: "staff · ", with: "") })
                    }
                    Text(usage).font(.system(size: 12)).foregroundStyle(Theme.faint)
                }
                .padding(.leading, 30)
            }
        }
        .padding(18)
        .background(hover || expanded ? Theme.cardHover : Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onHover { hover = $0 }
    }

    private var title: String {
        let what = run.isScheduled ? (run.employeeId.hasPrefix("builtin-") ? "Check" : "Scheduled run") : run.task
        return showEmployee ? "\(run.employee): \(what)" : what
    }

    private var triggerLabel: String {
        switch run.trigger {
        case "schedule": "On schedule"
        case "voice": "Asked by voice"
        case "telegram": "Asked on Telegram"
        case "chat": "Asked in chat"
        case "dashboard": "From the dashboard"
        default: run.trigger.capitalized
        }
    }

    private var usage: String {
        var parts: [String] = [EmployeeStore.modelName(run.model).components(separatedBy: " ").first ?? ""]
        if let turns = run.turns { parts.append("\(turns) steps") }
        if let t = run.tokens { parts.append("\(compactCount(t.input)) tokens in, \(compactCount(t.output)) out") }
        if let s = run.seconds { parts.append("\(Int(s.rounded())) s") }
        if let error = run.error, run.status != "done" { parts.append(error) }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func compactCount(_ n: Int) -> String {
        n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1_000_000) : n >= 1000 ? "\(n / 1000)K" : "\(n)"
    }
}

// MARK: - Requests waiting for your yes

/// Something an employee wants done in your name (an email, a booking), with Approve / Decline.
private struct Approvals: View {
    let model: Genesis
    let items: [(run: EmployeeRun, proposal: EmployeeRun.Proposal)]
    @State private var declining: String?
    @State private var why = ""

    private func decline(_ item: (run: EmployeeRun, proposal: EmployeeRun.Proposal)) {
        model.decideEmployee(run: item.run.id, proposal: item.proposal.id, approve: false, why: why.trimmingCharacters(in: .whitespacesAndNewlines))
        declining = nil
    }

    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Label("Waiting for your yes", systemImage: "hand.raised").font(.system(size: 13, weight: .semibold)).foregroundStyle(.yellow)
                ForEach(items, id: \.proposal.id) { item in
                    VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .center, spacing: 14) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("\(item.run.employee) asks").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.muted)
                            Text(item.proposal.question ?? item.proposal.detail).font(.system(size: 15, weight: .medium)).textSelection(.enabled)
                            // The detail only when it adds something (an email's text), not when it repeats the question.
                            if let q = item.proposal.question, !q.contains(item.proposal.detail) {
                                Text(item.proposal.detail).font(.system(size: 12.5)).foregroundStyle(Theme.muted).lineLimit(4).textSelection(.enabled)
                            }
                        }
                        Spacer(minLength: 12)
                        if item.proposal.status == "approved" {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.mini)
                                Text("Doing it…").font(.system(size: 13)).foregroundStyle(Theme.muted)
                            }
                        } else if declining != item.proposal.id {
                            RoundButton(title: "Decline", filled: false) {
                                why = ""
                                declining = item.proposal.id
                            }
                            RoundButton(title: "Approve", icon: "checkmark") {
                                model.decideEmployee(run: item.run.id, proposal: item.proposal.id, approve: true)
                            }
                        }
                    }
                    // Declining asks why (optional): a lasting preference in the answer teaches the member for next time.
                    if declining == item.proposal.id {
                        HStack(spacing: 10) {
                            TextField("Why not? Optional: \(item.run.employee) learns from it", text: $why)
                                .textFieldStyle(.plain).font(.system(size: 14))
                                .padding(.horizontal, 14).padding(.vertical, 9)
                                .background(.white.opacity(0.06), in: Capsule())
                                .onSubmit { decline(item) }
                                .accessibilityLabel("Why not")
                            RoundButton(title: "Cancel", filled: false) { declining = nil }
                            RoundButton(title: "Decline", icon: "xmark") { decline(item) }
                        }
                        .padding(.top, 10)
                    }
                    }
                    .padding(16)
                    .background(Color.yellow.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.yellow.opacity(0.25)))
                }
            }
            .padding(.bottom, 6)
        }
    }
}


// MARK: - How you like it (each member's playbook)

/// One rule in a member's playbook: learned from your feedback, or written by you.
struct PlaybookRule: Decodable, Identifiable, Equatable {
    let id: String
    let text: String
    let source: String // change | decline | told | edited
    let from: String?
    let at: String

    /// "From your change on Leaf Tea Shop · 25 Nov"
    var origin: String {
        let day = String(at.prefix(10))
        let parse = ISO8601DateFormatter()
        parse.formatOptions = [.withInternetDateTime, .withFractionalSeconds] // the engine writes milliseconds
        let date = parse.date(from: at).map { $0.formatted(.dateTime.day().month(.abbreviated)) } ?? day
        let how = switch source {
        case "change": "From your change" + (from.map { " on \($0)" } ?? "")
        case "decline": "From why you declined" + (from.map { ": \($0)" } ?? "")
        case "told": "You told Genesis"
        default: "Written by you"
        }
        return "\(how) · \(date)"
    }
}

/// The member's "how you like it" list: what it follows on every task. Learned rules can be edited or removed, and you
/// can add your own. Changes are saved straight away (the engine keeps the file).
private struct PlaybookCard: View {
    let model: Genesis
    let store: EmployeeStore
    let employee: Employee
    @State private var rules: [PlaybookRule] = []
    @State private var drafts: [String: String] = [:]
    @State private var adding = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("How you like it").font(.system(size: 16, weight: .semibold))
                Text("\(employee.name) follows these on every task. They're learned from your changes, from why you declined something, and from what you tell Genesis. Edit or add your own.")
                    .font(.system(size: 12.5)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            if rules.isEmpty {
                Text("Nothing yet.").font(.system(size: 13.5)).foregroundStyle(Theme.faint)
            }
            ForEach(rules) { rule in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: rule.source == "edited" ? "pencil" : "sparkles").font(.system(size: 13)).foregroundStyle(Theme.muted)
                        .frame(width: 18).padding(.top, 3)
                    VStack(alignment: .leading, spacing: 3) {
                        TextField("Rule", text: Binding(get: { drafts[rule.id] ?? rule.text }, set: { drafts[rule.id] = $0 }), axis: .vertical)
                            .textFieldStyle(.plain).font(.system(size: 14.5))
                            .onSubmit { save(rule) }
                            .accessibilityLabel("Rule: \(rule.text)")
                        Text(rule.origin).font(.system(size: 11.5)).foregroundStyle(Theme.faint)
                    }
                    Spacer(minLength: 8)
                    if let draft = drafts[rule.id], draft != rule.text {
                        RoundButton(title: "Save", filled: true) { save(rule) }
                    }
                    Button { model.playbookRemove(member: employee.id, rules: [rule.id]) } label: {
                        Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.muted)
                            .frame(width: 26, height: 26).background(.white.opacity(0.06), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove rule: \(rule.text)")
                }
                .padding(.vertical, 4)
            }
            HStack(spacing: 10) {
                TextField("Add how you like it, e.g. “Always include a version for dark backgrounds”", text: $adding)
                    .textFieldStyle(.plain).font(.system(size: 14))
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(.white.opacity(0.06), in: Capsule())
                    .onSubmit(add)
                    .accessibilityLabel("Add a rule")
                RoundButton(title: "Add", icon: "plus", action: add)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onAppear(perform: reload)
        .onChange(of: model.playbookRevision) { reload() }
        .onChange(of: employee.id) { reload() }
    }

    private func reload() {
        rules = store.playbook(employee.id)
        drafts = drafts.filter { id, text in rules.contains { $0.id == id && $0.text != text } }
    }

    private func save(_ rule: PlaybookRule) {
        guard let text = drafts[rule.id]?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty, text != rule.text else { return }
        model.playbookEdit(member: employee.id, rule: rule.id, text: text)
        drafts[rule.id] = nil
    }

    private func add() {
        let text = adding.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        model.playbookAdd(member: employee.id, text: text)
        adding = ""
    }
}

/// "Logo designer learned: Always include a version for dark backgrounds." with Undo, after your feedback taught a member
/// something. It goes by itself after a while.
struct LessonNote: View {
    let model: Genesis

    var body: some View {
        if let lesson = model.lesson {
            HStack(spacing: 12) {
                Image(systemName: "sparkles").font(.system(size: 15)).foregroundStyle(.yellow)
                Text(lesson.text).font(.system(size: 13.5)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                RoundButton(title: "Undo", filled: false) { model.undoLesson() }
                Button { model.lesson = nil } label: {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.muted)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
            .frame(maxWidth: 620)
            .background(Color(white: 0.2), in: Capsule())
            .padding(.bottom, 22)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .task(id: lesson.id) {
                try? await Task.sleep(for: .seconds(20))
                if model.lesson?.id == lesson.id { withAnimation { model.lesson = nil } }
            }
        }
    }
}
