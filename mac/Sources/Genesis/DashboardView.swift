import SwiftUI

/// Genesis's home on the Mac: insights, everything it has said and referenced, and what it remembers.
/// Which dashboard page is showing; shared so the menu bar can open a specific one.
@MainActor @Observable
final class DashboardNav {
    var page: DashboardView.Page = .home
    /// Employees page: the employee open in detail, and a run to show expanded (deep links: genesis://employees?id=…&run=…).
    var employee: String?
    var run: String?
    /// The employee being edited ("new" for a new one), and a section of the editor to open at.
    var editing: String?
    var editorSection: String?
    /// Settings: a section to scroll to (genesis://settings?section=you|about|voice|listening|systems|phone|permissions|export).
    var settingsSection: String?
    /// Projects page: the project open on its board.
    var project: String?
    /// A goal sent from the Crew page is being planned: the Projects page shows it and opens the plan when it's back.
    var planning = false
    /// New crew member from a template (its title).
    var template: String?
    /// Crew page: a routine open for review (genesis://crew?routine=…).
    var routine: String?
}

struct DashboardView: View {
    let model: Genesis
    let store: Store
    let employees: EmployeeStore
    let projects: ProjectStore
    let health: HealthStore
    let settings: GenesisSettings
    @Bindable var nav: DashboardNav

    enum Page: String, CaseIterable, Identifiable {
        case home = "Home", today = "Today", history = "History", employees = "Crew", projects = "Projects", career = "Career", memory = "Memory", dictation = "Dictation", health = "Health", settings = "Settings"
        var id: String { rawValue }
        var icon: String {
            switch self {
            case .home: "house"
            case .today: "waveform"
            case .history: "clock.arrow.circlepath"
            case .employees: "person.2"
            case .projects: "rectangle.3.group"
            case .career: "briefcase"
            case .health: "heart.text.square"
            case .memory: "brain"
            case .dictation: "mic"
            case .settings: "gearshape"
            }
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            Sidebar(model: model, store: store, employees: employees, projects: projects, health: health, nav: nav, page: $nav.page)
                .padding(14)
            Group {
                switch nav.page {
                case .home: HomePage(model: model, store: store, page: $nav.page)
                case .today: TodayPage(model: model, store: store)
                case .history: HistoryPage(store: store)
                case .employees: EmployeesPage(model: model, store: employees, projects: projects, nav: nav)
                case .projects: ProjectsPage(model: model, store: projects, crew: employees, nav: nav)
                case .career: CareerPage(model: model, store: model.career, crew: employees, nav: nav)
                case .health: HealthPage(model: model, store: health)
                case .memory: MemoryPage(store: store)
                case .dictation: DictationPage(model: model, settings: settings)
                case .settings: SettingsPage(model: model, settings: settings, nav: nav)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .overlay(alignment: .bottom) { LessonNote(model: model).animation(.easeOut(duration: 0.2), value: model.lesson?.id) }
        .background(Theme.bg)
        .foregroundStyle(Theme.text)
        .environment(\.colorScheme, .dark)
        .onChange(of: model.revision) { store.reload(); health.reload() }
        .onChange(of: model.employeeRevision) { employees.reload() }
        .onChange(of: model.projectRevision) { projects.reload() } // keeps the sidebar's "waiting for your yes" badge current
        .onChange(of: model.careerRevision) { model.career.reload() } // the sidebar's count of new matches
        .onAppear { store.reload() }
    }
}

enum Theme {
    static let bg = Color(white: 0.065)
    static let panel = Color(white: 0.105)
    static let card = Color(white: 0.15)
    static let cardHover = Color(white: 0.18)
    static let text = Color(white: 0.96)
    static let muted = Color(white: 0.6)
    static let faint = Color(white: 0.38)
}

// MARK: - Sidebar

private struct Sidebar: View {
    let model: Genesis
    let store: Store
    let employees: EmployeeStore
    let projects: ProjectStore
    let health: HealthStore
    let nav: DashboardNav
    @Binding var page: DashboardView.Page

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(nsImage: GenesisGlyph.image(size: 22, template: false))
                Text("Genesis").font(.system(size: 22, weight: .semibold))
            }
            .padding(.top, 34)
            .padding(.bottom, 22)
            .padding(.horizontal, 10)

            ForEach(DashboardView.Page.allCases) { p in
                Button {
                    page = p
                    // Employees in the sidebar always goes back to the list, even from an employee's page.
                    if p == .employees { nav.employee = nil; nav.editing = nil; nav.run = nil }
                    if p == .projects { nav.project = nil }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: p.icon).frame(width: 20)
                        Text(p.rawValue)
                        Spacer()
                        if p == .memory, !store.facts.isEmpty {
                            Text("\(store.facts.count)").font(.system(size: 12)).foregroundStyle(Theme.muted)
                        }
                        if p == .health, health.recentCount > 0 {
                            // Problems in the last day that haven't come right
                            Text("\(health.recentCount)").font(.system(size: 11.5, weight: .bold)).foregroundStyle(.white)
                                .padding(.horizontal, 7).padding(.vertical, 2).background(.orange, in: Capsule())
                        }
                        if p == .projects, projects.waitingForYou > 0 {
                            // Plans to approve, questions to answer
                            Text("\(projects.waitingForYou)").font(.system(size: 11.5, weight: .bold)).foregroundStyle(.black)
                                .padding(.horizontal, 7).padding(.vertical, 2).background(.yellow, in: Capsule())
                        }
                        if p == .career, !model.career.matches.isEmpty {
                            // New matches waiting for a look
                            Text("\(model.career.matches.count)").font(.system(size: 11.5, weight: .bold)).foregroundStyle(.black)
                                .padding(.horizontal, 7).padding(.vertical, 2).background(Color(red: 0.36, green: 0.88, blue: 1), in: Capsule())
                        }
                        if p == .employees, employees.pendingApprovals > 0 {
                            // Requests waiting for a yes
                            Text("\(employees.pendingApprovals)").font(.system(size: 11.5, weight: .bold)).foregroundStyle(.black)
                                .padding(.horizontal, 7).padding(.vertical, 2).background(.yellow, in: Capsule())
                        }
                    }
                    .font(.system(size: 15, weight: page == p ? .semibold : .regular))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(page == p ? Theme.card : .clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Spacer()

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Circle().fill(model.state == .offline ? Color.orange : Color.green).frame(width: 7, height: 7)
                    Text(statusText).font(.system(size: 13, weight: .medium))
                }
                if let u = model.usage { UsageMeter(usage: u) }
                Toggle(isOn: Binding(get: { model.handsFree }, set: { model.handsFree = $0 })) {
                    Text("Listen for “Genesis”").font(.system(size: 13))
                }
                .toggleStyle(SteadySwitch())
                .accessibilityLabel("Listen for Genesis")
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .frame(width: 220)
        .padding(10)
        .frame(maxHeight: .infinity)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var statusText: String {
        switch model.state {
        case .offline: "Starting up…"
        case .booting: "Booting…"
        case .idle: "Online"
        case .listening: "Listening…"
        case .transcribing: "Hearing you…"
        case .thinking: "Thinking…"
        case .speaking: "Speaking…"
        }
    }
}

/// How much of the Claude plan's allowance is used (the busiest window), in the sidebar.
private struct UsageMeter: View {
    let usage: Genesis.Usage
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Text(usage.limited ? "Claude limit reached" : "Claude \(usage.percent)%").font(.system(size: 12.5, weight: .medium))
                if !usage.limited { Text("of \(usage.window)").font(.system(size: 11.5)).foregroundStyle(Theme.muted) }
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.08))
                    Capsule().fill(color).frame(width: max(4, geo.size.width * CGFloat(min(usage.percent, 100)) / 100))
                }
            }
            .frame(height: 4)
            Text(usage.limited ? "Back \(usage.resets)" : usage.lighter ? "Thinking lighter · resets \(usage.resets)" : "Resets \(usage.resets)")
                .font(.system(size: 11.5)).foregroundStyle(Theme.muted).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
    private var color: Color { usage.limited ? .red : usage.percent >= 80 ? .yellow : .white.opacity(0.55) }
}

// MARK: - Home

private struct HomePage: View {
    let model: Genesis
    let store: Store
    @Binding var page: DashboardView.Page

    var body: some View {
        ScrollView {
            HStack(alignment: .top, spacing: 22) {
                VStack(alignment: .leading, spacing: 22) {
                    hero
                    Text("Insights").font(.system(size: 26, weight: .semibold)).foregroundStyle(Theme.muted)
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 18), GridItem(.flexible(), spacing: 18)], spacing: 18) {
                        Stat(value: "\(store.conversations)", unit: store.conversations == 1 ? "chat" : "chats", label: "Conversations")
                        Stat(value: compact(store.wordsYouSaid + store.wordsGenesisSaid), unit: "words",
                             label: "Exchanged · you \(compact(store.wordsYouSaid)), Genesis \(compact(store.wordsGenesisSaid))")
                        Stat(value: "\(store.pagesReferenced)", unit: "sources", label: "Pages and files referenced")
                        Stat(value: "\(store.facts.count)", unit: store.facts.count == 1 ? "fact" : "facts", label: "Things Genesis remembers")
                    }
                    ActivityCard(store: store)
                }
                .frame(maxWidth: .infinity)

                VStack(spacing: 18) {
                    FollowUpsCard(model: model)
                    ShortcutsCard()
                    if !store.topTools.isEmpty { TopToolsCard(store: store) }
                    if let last = store.turns.first(where: { !$0.isBriefing }) {
                        Button { page = .history } label: { LastChatCard(turn: last) }.buttonStyle(.plain)
                    }
                }
                .frame(width: 270)
            }
            .padding(.horizontal, 34)
            .padding(.vertical, 30)
        }
        .scrollIndicators(.never)
    }

    private var hero: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 10) {
                Text(greeting).font(.system(size: 54, weight: .semibold)).tracking(-1)
                Text("Say “Genesis…”, press ⌥Space, or click the dots.")
                    .font(.system(size: 16)).foregroundStyle(Theme.muted)
            }
            Spacer()
            DotsView(model: model, adaptive: false)
                .frame(width: 210, height: 210)
        }
        .padding(.top, 8)
    }

    private var greeting: String {
        let h = Calendar.current.component(.hour, from: Date())
        let part = h < 12 ? "Morning" : h < 17 ? "Afternoon" : "Evening"
        let owner = Profile.load(root: model.root).owner
        return owner.isEmpty ? "\(part)." : "\(part), \(owner)."
    }
}

private struct Stat: View {
    let value: String
    let unit: String
    let label: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(value).font(.system(size: 34, weight: .semibold)).monospacedDigit()
                Text(unit).font(.system(size: 17, weight: .medium))
            }
            Text(label).font(.system(size: 15)).foregroundStyle(Theme.muted).lineLimit(1)
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

private struct ActivityCard: View {
    let store: Store
    private let weeks = 22

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                streak("\(store.activeDays)", "Active days")
                streak("\(store.currentStreak)", "Current streak")
                streak("\(store.longestStreak)", "Longest streak")
            }
            heatmap
            HStack(spacing: 6) {
                Text("Less").foregroundStyle(Theme.muted)
                ForEach([0.12, 0.35, 0.6, 0.95], id: \.self) { o in
                    RoundedRectangle(cornerRadius: 3).fill(.white.opacity(o)).frame(width: 12, height: 12)
                }
                Text("More").foregroundStyle(Theme.muted)
            }
            .font(.system(size: 13))
        }
        .padding(24)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func streak(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(value).font(.system(size: 32, weight: .semibold)).monospacedDigit()
                Text("days").font(.system(size: 16, weight: .medium))
            }
            Text(label).font(.system(size: 15)).foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var heatmap: some View {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let weekday = cal.component(.weekday, from: today) - 1 // 0 = Sunday
        let start = cal.date(byAdding: .day, value: -(weeks - 1) * 7 - weekday, to: today)!
        let counts = store.perDay
        let peak = max(counts.values.max() ?? 1, 1)
        return HStack(alignment: .top, spacing: 5) {
            VStack(spacing: 5) {
                ForEach(Array(["S", "M", "T", "W", "T", "F", "S"].enumerated()), id: \.offset) { _, d in
                    Text(d).font(.system(size: 10)).foregroundStyle(Theme.faint).frame(width: 12, height: 14)
                }
            }
            ForEach(0..<weeks, id: \.self) { w in
                VStack(spacing: 5) {
                    ForEach(0..<7, id: \.self) { d in
                        let day = cal.date(byAdding: .day, value: w * 7 + d, to: start)!
                        let n = counts[day] ?? 0
                        RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                            .fill(day > today ? .clear : n == 0 ? .white.opacity(0.06) : .white.opacity(0.25 + 0.7 * Double(n) / Double(peak)))
                            .frame(height: 14)
                            .help(n == 0 ? day.formatted(date: .abbreviated, time: .omitted)
                                  : "\(day.formatted(date: .abbreviated, time: .omitted)) · \(n) \(n == 1 ? "chat" : "chats")")
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
    }
}

private struct ShortcutsCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            shortcut("Talk", ["⌥", "Space"])
            shortcut("Type", ["⌥", "⇧", "Space"])
            VStack(alignment: .leading, spacing: 8) {
                Text("Hands-free").foregroundStyle(Theme.muted)
                Keycap(text: "“Genesis, …”")
            }
        }
        .font(.system(size: 15))
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func shortcut(_ label: String, _ keys: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).foregroundStyle(Theme.muted)
            HStack(spacing: 6) { ForEach(keys, id: \.self) { Keycap(text: $0) } }
        }
    }
}

private struct Keycap: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 14, weight: .semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(.white.opacity(0.18)))
    }
}

private struct TopToolsCard: View {
    let store: Store
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Most used").font(.system(size: 15)).foregroundStyle(Theme.muted)
            ForEach(store.topTools, id: \.name) { t in
                HStack {
                    Text(t.name).lineLimit(1)
                    Spacer()
                    Text("\(t.count)").monospacedDigit().foregroundStyle(Theme.muted)
                }
                .font(.system(size: 14))
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

private struct LastChatCard: View {
    let turn: Turn
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Last conversation").font(.system(size: 15)).foregroundStyle(Theme.muted)
            Text(turn.prompt).font(.system(size: 15, weight: .semibold)).lineLimit(2)
            Text(plain(turn.reply)).font(.system(size: 14)).foregroundStyle(Theme.muted).lineLimit(4)
            Text(turn.date.formatted(.relative(presentation: .named))).font(.system(size: 12)).foregroundStyle(Theme.faint)
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

// MARK: - History

private struct HistoryPage: View {
    let store: Store
    @State private var search = ""
    @State private var open: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: "History", subtitle: "Everything you've asked Genesis, and what it looked at to answer.")
            SearchField(text: $search, prompt: "Search conversations")
            if filtered.isEmpty {
                Empty(icon: "clock.arrow.circlepath",
                      text: store.turns.isEmpty ? "Nothing yet. Say “Genesis…” and your conversations will show up here." : "No matches.")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10, pinnedViews: []) {
                        ForEach(groups, id: \.day) { group in
                            Text(dayTitle(group.day))
                                .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted)
                                .padding(.top, 14).padding(.leading, 4)
                            ForEach(group.turns) { turn in
                                TurnRow(turn: turn, expanded: open == turn.id) {
                                    withAnimation(.easeOut(duration: 0.18)) { open = open == turn.id ? nil : turn.id }
                                }
                            }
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

    private var filtered: [Turn] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return store.turns }
        return store.turns.filter {
            $0.prompt.lowercased().contains(q) || $0.reply.lowercased().contains(q)
                || $0.references.contains { ($0.title ?? "").lowercased().contains(q) || $0.url.lowercased().contains(q) }
        }
    }

    private var groups: [(day: Date, turns: [Turn])] {
        let cal = Calendar.current
        var out: [(day: Date, turns: [Turn])] = []
        for t in filtered {
            let d = cal.startOfDay(for: t.date)
            if out.last?.day == d { out[out.count - 1].turns.append(t) } else { out.append((d, [t])) }
        }
        return out
    }

    private func dayTitle(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "Today" }
        if cal.isDateInYesterday(d) { return "Yesterday" }
        return d.formatted(.dateTime.weekday(.wide).month(.wide).day())
    }
}

private struct TurnRow: View {
    let turn: Turn
    let expanded: Bool
    let toggle: () -> Void
    @State private var hover = false
    @State private var showSeen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button(action: toggle) {
                HStack(alignment: .top, spacing: 14) {
                    Image(systemName: icon).font(.system(size: 14)).foregroundStyle(Theme.muted).frame(width: 18).padding(.top, 2)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(turn.prompt).font(.system(size: 15, weight: .semibold)).lineLimit(expanded ? nil : 1)
                        if !expanded {
                            Text(plain(turn.reply)).font(.system(size: 14)).foregroundStyle(Theme.muted).lineLimit(2)
                        }
                    }
                    Spacer(minLength: 12)
                    VStack(alignment: .trailing, spacing: 6) {
                        Text(turn.date.formatted(date: .omitted, time: .shortened)).font(.system(size: 12)).foregroundStyle(Theme.faint)
                        if !turn.references.isEmpty {
                            Label("\(turn.references.count)", systemImage: "link").font(.system(size: 12)).foregroundStyle(Theme.faint)
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                Text(LocalizedStringKey(turn.reply))
                    .font(.system(size: 14.5)).lineSpacing(3).textSelection(.enabled)
                    .padding(.leading, 32)
                if !turn.cited.isEmpty || !turn.seen.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(turn.cited.isEmpty ? "Looked at" : "Sources").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted)
                        ForEach(turn.cited.isEmpty ? turn.seen : turn.cited, id: \.url) { ReferenceLink(ref: $0) }
                        if !turn.cited.isEmpty && !turn.seen.isEmpty {
                            Button(showSeen ? "Hide \(turn.seen.count) more" : "Also looked at \(turn.seen.count) more") { showSeen.toggle() }
                                .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Theme.muted)
                            if showSeen { ForEach(turn.seen, id: \.url) { ReferenceLink(ref: $0) } }
                        }
                    }
                    .padding(.leading, 32)
                }
                if !turn.tools.isEmpty {
                    FlowChips(items: turn.tools.map { String($0.split(separator: ":").first ?? "").replacingOccurrences(of: "genesis · ", with: "") })
                        .padding(.leading, 32)
                }
            }
        }
        .padding(18)
        .background(hover || expanded ? Theme.cardHover : Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onHover { hover = $0 }
    }

    private var icon: String {
        if turn.isBriefing { return "sunrise" }
        return turn.channel == "voice" ? "waveform" : "keyboard"
    }
}

private struct ReferenceLink: View {
    let ref: Turn.Reference
    var body: some View {
        Link(destination: URL(string: ref.url) ?? URL(fileURLWithPath: "/")) {
            HStack(spacing: 10) {
                Image(systemName: ref.url.hasPrefix("file:") ? "doc.text" : "globe").frame(width: 16).foregroundStyle(Theme.muted)
                VStack(alignment: .leading, spacing: 1) {
                    Text(ref.title ?? host).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                    Text(host).font(.system(size: 12)).foregroundStyle(Theme.faint).lineLimit(1)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var host: String {
        if ref.url.hasPrefix("file://") { return URL(string: ref.url)?.lastPathComponent ?? ref.url }
        return URL(string: ref.url)?.host() ?? ref.url
    }
}

/// Chips with a remove button (Settings → Systems to watch).
private struct RemovableChips: View {
    let items: [String]
    let remove: (String) -> Void
    var body: some View {
        if !items.isEmpty {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 6, alignment: .leading)], alignment: .leading, spacing: 6) {
                ForEach(items, id: \.self) { item in
                    HStack(spacing: 6) {
                        Text(item).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
                        Button { remove(item) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                            .buttonStyle(.plain).foregroundStyle(Theme.muted).help("Stop watching \(item)")
                            .accessibilityLabel("Stop watching \(item)")
                    }
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(.white.opacity(0.06), in: Capsule())
                }
            }
        }
    }
}

struct FlowChips: View {
    let items: [String]
    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(Set(items)).sorted(), id: \.self) { item in
                Text(item).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.muted)
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(.white.opacity(0.06), in: Capsule())
            }
        }
    }
}

// MARK: - Today

private struct TodayPage: View {
    let model: Genesis
    let store: Store
    @State private var search = ""
    @State private var openDay: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PageHeader(title: "Today",
                           subtitle: model.handsFree
                               ? "Everything Genesis heard today, on this Mac. Tonight it becomes a summary and the transcript is deleted."
                               : "Listening is off, so nothing new is being transcribed. Turn on “Listen for Genesis” to keep today's transcript.")
                if store.today.count > 8 { SearchField(text: $search, prompt: "Search today") }
                if lines.isEmpty {
                    Empty(icon: "waveform", text: store.today.isEmpty ? "Nothing heard yet today." : "No matches.")
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                            HStack(alignment: .firstTextBaseline, spacing: 14) {
                                Text(line.date.formatted(date: .omitted, time: .shortened))
                                    .font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.faint)
                                    .frame(width: 64, alignment: .leading)
                                Text(line.text)
                                    .font(.system(size: 14.5, weight: line.toGenesis ? .semibold : .regular))
                                    .foregroundStyle(line.toGenesis ? Theme.text : Theme.muted)
                                    .textSelection(.enabled)
                                Spacer(minLength: 0)
                                if line.toGenesis {
                                    Image(nsImage: GenesisGlyph.image(size: 13, template: false)).help("Said to Genesis")
                                }
                            }
                            .padding(.vertical, 7)
                        }
                    }
                    .padding(.horizontal, 20).padding(.vertical, 12)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }

                if !store.summaries.isEmpty {
                    Text("Earlier days").font(.system(size: 22, weight: .semibold)).foregroundStyle(Theme.muted).padding(.top, 12)
                    ForEach(store.summaries) { day in
                        VStack(alignment: .leading, spacing: 12) {
                            Button {
                                withAnimation(.easeOut(duration: 0.18)) { openDay = openDay == day.id ? nil : day.id }
                            } label: {
                                HStack {
                                    Text(title(day)).font(.system(size: 16, weight: .semibold))
                                    Spacer()
                                    Image(systemName: openDay == day.id ? "chevron.up" : "chevron.down").foregroundStyle(Theme.muted)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            if openDay == day.id { MarkdownBlock(markdown: day.markdown) }
                        }
                        .padding(20)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    }
                }
            }
            .padding(.horizontal, 34)
            .padding(.vertical, 30)
        }
        .scrollIndicators(.never)
        .task {
            // The transcript grows without a reply happening, so refresh while this page is open.
            while !Task.isCancelled {
                store.reloadDays()
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }

    private var lines: [HeardLine] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        let all = store.today.reversed() as [HeardLine]
        return q.isEmpty ? all : all.filter { $0.text.lowercased().contains(q) }
    }

    private func title(_ day: DaySummary) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: day.id) else { return day.id }
        return d.formatted(.dateTime.weekday(.wide).day().month(.wide).year())
    }
}

/// Just enough markdown for day summaries: ## headings, - bullets, - [ ] to-dos and inline styling.
struct MarkdownBlock: View {
    let markdown: String

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(markdown.split(separator: "\n", omittingEmptySubsequences: true).enumerated()), id: \.offset) { _, raw in
                let line = String(raw)
                if line.hasPrefix("# ") {
                    EmptyView()
                } else if line.hasPrefix("## ") {
                    Text(line.dropFirst(3)).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted).padding(.top, 8)
                } else if line.hasPrefix("- [ ] ") || line.hasPrefix("- [x] ") {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: line.hasPrefix("- [x] ") ? "checkmark.square" : "square").foregroundStyle(Theme.muted)
                        Text(LocalizedStringKey(String(line.dropFirst(6))))
                    }
                } else if line.hasPrefix("- ") {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•").foregroundStyle(Theme.muted)
                        Text(LocalizedStringKey(String(line.dropFirst(2))))
                    }
                } else {
                    Text(LocalizedStringKey(line))
                }
            }
        }
        .font(.system(size: 14))
        .textSelection(.enabled)
    }
}

// MARK: - Settings

private struct SettingsPage: View {
    let model: Genesis
    @Bindable var settings: GenesisSettings
    let nav: DashboardNav
    @State private var showVoices = false
    @State private var newSite = ""
    @State private var newServer = ""
    @State private var exportChosen: Set<String> = Set(GenesisExport.parts.filter(\.onByDefault).map(\.id))
    @State private var exportNote = ""

    private var current: GenesisSettings.Voice {
        GenesisSettings.voices.first { $0.id == settings.voice } ?? GenesisSettings.Voice(id: settings.voice)
    }

    var body: some View {
        ScrollViewReader { scroller in
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                PageHeader(title: "Settings", subtitle: "Changes apply straight away.")

                section("You", note: "Who \(settings.assistantName) works for, and how it talks about time, money and the weather.") {
                    field("Your name") { input("What it calls you", text: $settings.owner) }
                    field("Its name") { input("Genesis", text: $settings.assistantName) }
                    field("Time zone") { input(TimeZone.current.identifier, text: $settings.timezone) }
                    field("Currency") {
                        HStack(spacing: 8) {
                            input("Code, e.g. EUR", text: $settings.currencyCode).frame(width: 130)
                            input("Symbol, e.g. €", text: $settings.currencySymbol).frame(width: 120)
                            input("Said as, e.g. euros", text: $settings.currencyName)
                        }
                    }
                    HStack(spacing: 12) {
                        PillButton(title: "Save") { saveProfile() }
                        if !settings.profileNote.isEmpty { Text(settings.profileNote).font(.system(size: 12)).foregroundStyle(Theme.muted) }
                    }
                    field("Location") {
                        HStack(spacing: 10) {
                            input("City, for the weather", text: $settings.location)
                                .onSubmit { Task { await settings.saveLocation() } }
                            PillButton(title: "Update") { Task { await settings.saveLocation() } }
                        }
                    }
                    if !settings.locationNote.isEmpty { Text(settings.locationNote).font(.system(size: 12)).foregroundStyle(Theme.muted) }
                }
                .id("you")

                section("About you", note: "Anything \(settings.assistantName) should always keep in mind about who it is and how to help you: the way you like answers, its story, what it's for. Facts it picks up as you talk live on the Memory page.") {
                    TextEditor(text: $settings.personaNotes)
                        .font(.system(size: 13.5))
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .frame(minHeight: 110)
                        .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    HStack(spacing: 12) {
                        PillButton(title: "Save") {
                            settings.savePersona()
                            model.settingsChanged()
                        }
                        if !settings.personaNote.isEmpty { Text(settings.personaNote).font(.system(size: 12)).foregroundStyle(Theme.muted) }
                    }
                }
                .id("about")

                section("Voice", note: "Genesis's voice runs on this Mac (Kokoro).") {
                    VoiceDownloadRow(model: model)
                    HStack(spacing: 14) {
                        Image(systemName: "waveform").font(.system(size: 18))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(current.name).font(.system(size: 16, weight: .semibold))
                            Text("\(current.accent) \(current.gender)").font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                        }
                        Spacer()
                        PillButton(title: "Preview") { preview() }
                    }
                    HStack(spacing: 14) {
                        Text("Speed").foregroundStyle(Theme.muted)
                        Slider(value: $settings.speed, in: 0.8...1.3, step: 0.05) { editing in
                            if !editing { settings.saveVoice(); preview() }
                        }
                        .frame(maxWidth: 320)
                        Text(String(format: "%.2f×", settings.speed)).monospacedDigit().foregroundStyle(Theme.muted)
                    }
                    .font(.system(size: 14))
                    Button(showVoices ? "Hide other voices" : "Try another voice") {
                        withAnimation(.easeOut(duration: 0.18)) { showVoices.toggle() }
                    }
                    .buttonStyle(.plain).font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                    if showVoices {
                        Text("Other voices download the first time you pick them (about half a megabyte each).")
                            .font(.system(size: 12)).foregroundStyle(Theme.faint)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 10)], spacing: 10) {
                            ForEach(GenesisSettings.voices.filter { $0.id != settings.voice }) { v in
                                Button { choose(v) } label: {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(v.name).font(.system(size: 14, weight: .semibold))
                                        Text("\(v.accent) \(v.gender)").font(.system(size: 11.5)).foregroundStyle(Theme.muted)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 12).padding(.vertical, 9)
                                    .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .id("voice")

                section("Listening", note: "Genesis transcribes what it hears today on this Mac, listens for its name, and summarises the day at night.") {
                    Toggle("Listen all day for “\(settings.wakeWords.split(separator: ",").first.map(String.init)?.capitalized ?? "Genesis")”",
                           isOn: Binding(get: { model.handsFree }, set: { model.handsFree = $0 }))
                    Toggle("Echo cancellation (talk over Genesis to interrupt it)", isOn: Binding(
                        get: { settings.echoCancellation },
                        set: { settings.echoCancellation = $0; settings.saveListening(); model.restartEar() }))
                    HStack(spacing: 10) {
                        TextField("Wake words, comma separated", text: $settings.wakeWords)
                            .textFieldStyle(.plain).padding(10)
                            .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .onSubmit { settings.saveListening(); model.restartEar() }
                        PillButton(title: "Save") { settings.saveListening(); model.restartEar() }
                    }
                }
                .id("listening")

                VoiceEnrolment(model: model, voiceID: model.voiceID)

                section("Systems to watch", note: "\(settings.assistantName) checks these every few minutes, tells you when something breaks, and offers a fix where it has one.") {
                    field("Websites") {
                        VStack(alignment: .leading, spacing: 8) {
                            RemovableChips(items: settings.watchSites) { settings.removeWatched($0, servers: false) }
                            HStack(spacing: 10) {
                                input("example.com", text: $newSite).onSubmit { addSite() }
                                PillButton(title: "Add") { addSite() }
                            }
                        }
                    }
                    field("Servers") {
                        VStack(alignment: .leading, spacing: 8) {
                            RemovableChips(items: settings.watchServers) { settings.removeWatched($0, servers: true) }
                            HStack(spacing: 10) {
                                input("SSH host, e.g. web-1", text: $newServer).onSubmit { addServer() }
                                PillButton(title: "Add") { addServer() }
                            }
                            Text("Checked over SSH with your own keys (the host as in ~/.ssh/config).")
                                .font(.system(size: 12)).foregroundStyle(Theme.faint)
                        }
                    }
                    Toggle("GitHub: failing checks and reviews waiting on you (uses the gh command)", isOn: Binding(
                        get: { settings.watchGithub }, set: { settings.watchGithub = $0; settings.saveWatch() }))
                    Stepper(value: Binding(get: { settings.watchEvery }, set: { settings.watchEvery = $0; settings.saveWatch() }), in: 1...240) {
                        Text("Check every **\(settings.watchEvery) \(settings.watchEvery == 1 ? "minute" : "minutes")**")
                    }
                    if !settings.addOns.isEmpty {
                        field("Add-ons") {
                            VStack(alignment: .leading, spacing: 6) {
                                FlowChips(items: settings.addOns)
                                Text("Your own watchers, one file each in local/watchers. Edit them there.")
                                    .font(.system(size: 12)).foregroundStyle(Theme.faint)
                            }
                        }
                    }
                }
                .id("systems")

                section("Crew", note: "What crew members may do on their own, where they work, and how many at once. Each member can have its own in the Crew editor. Anything held waits for your yes on the Crew page, by voice or on your phone.") {
                    ForEach(GenesisSettings.crewActions) { action in
                        HStack(spacing: 12) {
                            Image(systemName: action.icon).foregroundStyle(Theme.muted).frame(width: 18)
                            Text(action.label)
                            Spacer()
                            if action.locked {
                                Label("Always asks", systemImage: "lock.fill")
                                    .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.muted)
                                    .help("Deleting and paying always wait for your yes. This can't be changed.")
                            } else {
                                Picker(action.label, selection: Binding(
                                    get: { settings.crewPolicy[action.id] ?? "ask" },
                                    set: { settings.crewPolicy[action.id] = $0; settings.saveCrew() })) {
                                    ForEach(GenesisSettings.verdicts, id: \.id) { Text($0.label).tag($0.id) }
                                }
                                .pickerStyle(.segmented).labelsHidden().frame(width: 300)
                            }
                        }
                    }
                    field("Project folder") {
                        HStack(spacing: 10) {
                            Text(settings.projectsFolder).font(.system(size: 13, design: .monospaced)).foregroundStyle(Theme.muted)
                                .lineLimit(1).truncationMode(.middle)
                                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                                .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            PillButton(title: "Choose…") { chooseProjectsFolder() }
                            Button("Show") {
                                try? FileManager.default.createDirectory(at: settings.projectsFolderURL, withIntermediateDirectories: true)
                                NSWorkspace.shared.open(settings.projectsFolderURL)
                            }
                            .buttonStyle(.plain).foregroundStyle(Theme.muted)
                        }
                    }
                    Text("Members with “Create and edit files” work only inside this folder, each in a folder of its own.")
                        .font(.system(size: 12)).foregroundStyle(Theme.faint)
                    HStack(spacing: 12) {
                        Image(systemName: "person.2").foregroundStyle(Theme.muted).frame(width: 18)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Working at once")
                            Text("Each is its own Claude session on your plan. Once usage passes 60%, they work one at a time.")
                                .font(.system(size: 12)).foregroundStyle(Theme.faint)
                        }
                        Spacer()
                        Picker("Working at once", selection: Binding(get: { settings.crewParallel }, set: { settings.crewParallel = $0; settings.saveCrew() })) {
                            ForEach(1...4, id: \.self) { Text("\($0)").tag($0) }
                        }
                        .pickerStyle(.segmented).labelsHidden().frame(width: 180)
                    }
                    HStack(spacing: 12) {
                        Image(systemName: "powerplug").foregroundStyle(Theme.muted).frame(width: 18)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Keep the Mac awake while the crew works")
                            Text("Only when it's plugged in. On battery it sleeps as usual, and the work picks up again when it wakes.")
                                .font(.system(size: 12)).foregroundStyle(Theme.faint)
                        }
                        Spacer()
                        Toggle("Keep the Mac awake while the crew works", isOn: Binding(get: { settings.crewKeepAwake }, set: { settings.crewKeepAwake = $0; settings.saveCrew() }))
                            .toggleStyle(.switch).labelsHidden()
                    }
                }
                .id("crew")

                section("Phone", note: "Talk to Genesis from Telegram when you're away from the Mac. Reminders come to your phone when nobody's at the Mac.") {
                    if !settings.pairedWith.isEmpty {
                        HStack(spacing: 12) {
                            Image(systemName: "checkmark.circle.fill")
                            Text("Paired with \(settings.pairedWith)\(settings.botName.isEmpty ? "" : " via @\(settings.botName)")")
                            Spacer()
                            Button("Unpair") { settings.unpairTelegram() }.buttonStyle(.plain).foregroundStyle(Theme.muted)
                        }
                    } else if !settings.pairCode.isEmpty {
                        Text("Now open **@\(settings.botName)** in Telegram and send: `/pair \(settings.pairCode)`")
                        Text("This page updates once it's paired.").font(.system(size: 12)).foregroundStyle(Theme.muted)
                    } else {
                        Text("1. In Telegram, message **@BotFather**, send `/newbot`, and pick a name.\n2. Paste the token it gives you here.")
                            .font(.system(size: 13)).foregroundStyle(Theme.muted)
                        HStack(spacing: 10) {
                            SecureField("Bot token", text: $settings.telegramToken)
                                .textFieldStyle(.plain).padding(10)
                                .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .onSubmit { Task { await settings.saveTelegram() } }
                            PillButton(title: "Connect") { Task { await settings.saveTelegram() } }
                        }
                    }
                    if !settings.telegramNote.isEmpty { Text(settings.telegramNote).font(.system(size: 12)).foregroundStyle(Theme.muted) }
                    HStack(spacing: 12) {
                        Stepper(value: Binding(get: { settings.imageDays }, set: { settings.imageDays = $0; settings.saveImageDays() }), in: 1...90) {
                            Text("Keep images you send for **\(settings.imageDays) \(settings.imageDays == 1 ? "day" : "days")**")
                        }
                        Spacer()
                        Button("Show folder") {
                            try? FileManager.default.createDirectory(at: settings.imagesFolder, withIntermediateDirectories: true)
                            NSWorkspace.shared.open(settings.imagesFolder)
                        }
                        .buttonStyle(.plain).foregroundStyle(Theme.muted)
                    }
                    Text("Saved in Pictures › Genesis so you can use them on the Mac. Then they go to the Trash, unless you ask Genesis to keep one. Copies you make elsewhere stay.")
                        .font(.system(size: 12)).foregroundStyle(Theme.muted)
                }
                .id("phone")
                .task {
                    // Notice when the engine finishes pairing.
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(2))
                        if settings.pairedWith.isEmpty && !settings.pairCode.isEmpty { settings.loadTelegram() }
                    }
                }

                section("Figma", note: "How Genesis designs when you ask it to work in Figma.") {
                    Picker("", selection: Binding(get: { settings.figmaMethod }, set: { settings.figmaMethod = $0; settings.saveFigma() })) {
                        Text("Figma connector: real, editable layers (recommended)").tag("connector")
                        Text("Generate it as SVG and paste it in (Genesis always says so)").tag("svg")
                        Text("Mouse and keyboard only, like a person").tag("hands")
                    }
                    .pickerStyle(.radioGroup)
                    .labelsHidden()
                    if settings.figmaMethod == "connector" {
                        HStack(spacing: 12) {
                            Image(systemName: settings.figmaConnector == "connected" ? "checkmark.circle.fill" : "exclamationmark.circle")
                                .foregroundStyle(settings.figmaConnector == "connected" ? .green : .orange)
                            Text(settings.figmaConnector == "connected"
                                 ? "Figma is connected."
                                 : "Figma isn't connected yet. Connect it once at claude.ai (Settings › Connectors › Figma), then restart Genesis.")
                                .font(.system(size: 13))
                            Spacer()
                            if settings.figmaConnector != "connected" {
                                Button("Open claude.ai") { NSWorkspace.shared.open(URL(string: "https://claude.ai/settings/connectors")!) }
                                    .buttonStyle(.plain).foregroundStyle(Theme.muted)
                            }
                        }
                    } else if settings.figmaMethod == "hands" {
                        Text("Typing into Figma's fields doesn't work reliably yet; Genesis will stop and say so if it gets stuck.")
                            .font(.system(size: 12)).foregroundStyle(Theme.muted)
                    }
                }

                section("Permissions", note: "Genesis reads, looks, clicks and types for you without asking. It always checks with you out loud before sending an email or message, posting, buying or deleting, and asks first for anything risky that isn't allowed below.") {
                    if settings.allowed.isEmpty {
                        Text("Nothing extra is allowed. Pressing Always on an approval adds it here.")
                            .font(.system(size: 13)).foregroundStyle(Theme.muted)
                    } else {
                        Text("You said Always to these, so Genesis does them without asking:")
                            .font(.system(size: 13)).foregroundStyle(Theme.muted)
                        ForEach(settings.allowed, id: \.self) { tool in
                            HStack(spacing: 12) {
                                Image(systemName: tool == "Bash" ? "terminal" : "checkmark.shield")
                                    .foregroundStyle(Theme.muted).frame(width: 18)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(GenesisSettings.describe(tool)).font(.system(size: 14, weight: .medium))
                                    Text(tool).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.faint)
                                }
                                Spacer()
                                Button("Revoke") {
                                    if settings.revoke(tool) { model.permissionsChanged() }
                                }
                                .buttonStyle(.plain).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted)
                            }
                            .padding(.horizontal, 14).padding(.vertical, 10)
                            .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        if settings.allowed.count > 1 {
                            Button("Revoke all") {
                                if settings.revoke(nil) { model.permissionsChanged() }
                            }
                            .buttonStyle(.plain).font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                        }
                    }
                }
                .id("permissions")
                .onAppear { settings.loadAllowed() }

                section("Genesis bar", note: "Press \(BarPrefs.shared.label) anywhere to type to \(settings.assistantName), open apps and files, do sums, check your calendar and run the crew.") {
                    BarHotkeyRecorder { settings.saveBar() }
                    Toggle("Keep clipboard history", isOn: Binding(get: { settings.barClipboard }, set: { settings.barClipboard = $0; settings.saveBar() }))
                    Text("What you copy stays on this Mac for \(Int(ClipboardHistory.days)) days (the last \(ClipboardHistory.keep)), so you can paste it again from the bar: type “clipboard”. Passwords and anything apps mark as secret are never kept. Turning this off forgets everything it kept.")
                        .font(.system(size: 12)).foregroundStyle(Theme.muted)
                    BarQuicklinksEditor(links: $settings.barLinks) { settings.saveBar() }.padding(.top, 6)
                }
                .id("bar")

                section("General") {
                    Toggle("Start \(settings.assistantName) when I log in", isOn: Binding(
                        get: { settings.startAtLogin }, set: { settings.setStartAtLogin($0) }))
                    if !settings.loginNote.isEmpty { Text(settings.loginNote).font(.system(size: 12)).foregroundStyle(Theme.muted) }
                    HStack(spacing: 12) {
                        Text("First-run setup: name, Claude, permissions, voice, phone and crew.").foregroundStyle(Theme.muted)
                        Spacer()
                        PillButton(title: "Run setup again") { NSWorkspace.shared.open(URL(string: "genesis://setup")!) }
                    }
                }

                section("Export", note: "Save the parts you pick into one zip: a backup, or a move to another Mac.") {
                    let available = GenesisExport.available(root: model.root)
                    ForEach(available) { part in
                        VStack(alignment: .leading, spacing: 2) {
                            Toggle(isOn: Binding(
                                get: { exportChosen.contains(part.id) },
                                set: { on in if on { exportChosen.insert(part.id) } else { exportChosen.remove(part.id) } })) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(part.title).font(.system(size: 14, weight: .medium))
                                    Text(part.detail).font(.system(size: 12)).foregroundStyle(Theme.muted)
                                }
                            }
                            .toggleStyle(.checkbox)
                            if let warning = part.warning, exportChosen.contains(part.id) {
                                Label(warning, systemImage: "exclamationmark.triangle")
                                    .font(.system(size: 12)).foregroundStyle(.orange).padding(.leading, 22)
                            }
                        }
                    }
                    HStack(spacing: 12) {
                        PillButton(title: "Export…") { export(available) }
                        if !exportNote.isEmpty { Text(exportNote).font(.system(size: 12)).foregroundStyle(Theme.muted) }
                    }
                }
                .id("export")
            }
            .padding(.horizontal, 34)
            .padding(.vertical, 30)
        }
        .scrollIndicators(.never)
        .toggleStyle(.switch)
        .font(.system(size: 14))
        .onAppear { settings.load() }
        .task(id: nav.settingsSection) {
            guard let section = nav.settingsSection else { return }
            try? await Task.sleep(for: .milliseconds(150))
            withAnimation(.easeOut(duration: 0.25)) { scroller.scrollTo(section, anchor: .top) }
            nav.settingsSection = nil
        }
        }
    }

    private func saveProfile() {
        if settings.saveProfile() { model.restartEar() }
        model.settingsChanged()
    }

    private func chooseProjectsFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use this folder"
        panel.directoryURL = settings.projectsFolderURL
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        settings.projectsFolder = url.path.hasPrefix(home + "/") ? "~" + url.path.dropFirst(home.count) : url.path
        settings.saveCrew()
    }

    private func addSite() {
        if settings.addWatched(newSite, servers: false) { newSite = "" }
    }

    private func addServer() {
        if settings.addWatched(newServer, servers: true) { newServer = "" }
    }

    private func export(_ available: [GenesisExport.Part]) {
        let chosen = exportChosen.intersection(available.map(\.id))
        guard !chosen.isEmpty else { exportNote = "Pick at least one thing to export."; return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        let day = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate])
        panel.nameFieldStringValue = "\(settings.assistantName) export \(day).zip"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do {
            let parts = try GenesisExport.run(root: model.root, chosen: chosen, to: destination)
            exportNote = "Exported \(parts) \(parts == 1 ? "part" : "parts") to \(destination.lastPathComponent)."
            NSWorkspace.shared.activateFileViewerSelecting([destination])
        } catch {
            exportNote = "Export failed: \(error.localizedDescription)"
        }
    }

    private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text(label).foregroundStyle(Theme.muted).frame(width: 92, alignment: .leading).padding(.top, 10)
            content()
        }
    }

    private func input(_ placeholder: String, text: Binding<String>) -> some View {
        TextField(placeholder, text: text)
            .textFieldStyle(.plain).padding(10)
            .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func choose(_ v: GenesisSettings.Voice) {
        settings.voice = v.id
        settings.saveVoice()
        preview()
    }

    private func preview() {
        let name = GenesisSettings.voices.first { $0.id == settings.voice }?.name ?? "Genesis"
        let owner = Profile.load(root: model.root).owner
        model.preview("Hi\(owner.isEmpty ? "" : " \(owner)"). This is \(name). How do I sound?")
    }

    private func section<Content: View>(_ title: String, note: String? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.system(size: 18, weight: .semibold))
            if let note { Text(note).font(.system(size: 13)).foregroundStyle(Theme.muted) }
            content()
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

/// Settings: teach Genesis your voice by reading three short sentences.
struct VoiceEnrolment: View {
    let model: Genesis
    let voiceID: VoiceID

    /// Three sentences to read: with your name, Genesis's name and your city, so they sound like you talking to it.
    private var lines: [String] {
        let p = Profile.load(root: model.root)
        return [
            "Hey \(p.name), this is \(p.owner.isEmpty ? "me" : p.owner). I'm teaching you what my voice sounds like.",
            "Remind me to check the dashboard after lunch, and to call Sam about the release.",
            "What's the weather looking like\(p.city.isEmpty ? "" : " in \(p.city)") tomorrow morning? Should I take an umbrella?",
        ]
    }

    @State private var step: Int? // which line is being read
    @State private var testing = false
    @State private var clipStart: Double = 0
    @State private var clips: [Data] = []
    @State private var note = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Your voice").font(.system(size: 18, weight: .semibold))
            Text(voiceID.enrolled
                 ? "\(Profile.load(root: model.root).name) knows your voice. Today's transcript says when it was you, and replies without its name only count when they're yours."
                 : "Read three short sentences so \(Profile.load(root: model.root).name) can tell you apart from the TV and other people. Your voiceprint stays on this Mac.")
                .font(.system(size: 13)).foregroundStyle(Theme.muted)
            if let step {
                VStack(alignment: .leading, spacing: 12) {
                    Text("\(step + 1) of \(lines.count) · read this aloud, then press Next")
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted)
                    Text("“\(lines[step])”").font(.system(size: 20, weight: .medium))
                    HStack(spacing: 10) {
                        PillButton(title: step + 1 == lines.count ? "Finish" : "Next") { next() }
                        Button("Cancel") { self.step = nil; clips = [] }.buttonStyle(.plain).foregroundStyle(Theme.muted)
                    }
                }
                .padding(16)
                .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            } else {
                HStack(spacing: 12) {
                    PillButton(title: voiceID.enrolled ? "Retrain" : "Teach \(Profile.load(root: model.root).name) my voice") { start() }
                    if voiceID.enrolled {
                        PillButton(title: testing ? "Listening… say a sentence" : "Test my voice") { test() }
                            .disabled(testing)
                        Button("Forget my voice") { voiceID.forget(); note = "" }.buttonStyle(.plain).foregroundStyle(Theme.muted)
                    }
                }
            }
            if !note.isEmpty { Text(note).font(.system(size: 12)).foregroundStyle(Theme.muted) }
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    /// Record a few seconds and show how much it sounds like you.
    private func test() {
        testing = true
        note = ""
        Task {
            defer { testing = false }
            guard let from = await model.beginVoiceClip() else { note = "Genesis can't use the microphone."; return }
            try? await Task.sleep(for: .seconds(4))
            let clip = model.endVoiceClip(from: from)
            guard let score = await voiceID.score(clip, learn: false) else {
                note = "Couldn't hear enough to tell. Try a full sentence (is the voice server running?)."
                return
            }
            let percent = Int((max(0, score) * 100).rounded())
            switch VoiceID.verdict(score) {
            case true?: note = "\(percent)% match: that's you."
            case false?: note = "\(percent)% match: that doesn't sound like you. Retrain if it was."
            case nil: note = "\(percent)% match: not sure. Try a longer sentence, or retrain in a quieter moment."
            }
        }
    }

    private func start() {
        note = ""
        clips = []
        Task {
            guard let at = await model.beginVoiceClip() else { note = "Genesis can't use the microphone."; return }
            clipStart = at
            step = 0
        }
    }

    private func next() {
        guard let current = step else { return }
        let clip = model.endVoiceClip(from: clipStart)
        if clip.count < 16_000 * 2 * 2 { note = "That was very short. Read the whole sentence, then press Next."; return }
        clips.append(clip)
        note = ""
        if current + 1 < lines.count {
            Task {
                clipStart = await model.beginVoiceClip() ?? clipStart
                step = current + 1
            }
        } else {
            step = nil
            note = "Learning your voice…"
            Task { note = await voiceID.enroll(clips) ? "Done. Genesis knows your voice now." : "Couldn't learn your voice (is the voice server running?). Try again." }
        }
    }
}

private struct PillButton: View {
    let title: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.black)
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(.white, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Memory

private struct MemoryPage: View {
    let store: Store
    @State private var search = ""
    @State private var draft = ""
    @State private var editing: Fact.ID?
    @State private var editText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: "Memory",
                       subtitle: "What Genesis knows about you. It reads this before every reply, so edits apply straight away.")
            HStack(spacing: 10) {
                TextField("Teach Genesis something, e.g. “I prefer briefings at 7:30”", text: $draft)
                    .textFieldStyle(.plain).font(.system(size: 15))
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .onSubmit(add)
                Button(action: add) {
                    Text("Remember").font(.system(size: 14, weight: .semibold)).foregroundStyle(.black)
                        .padding(.horizontal, 18).padding(.vertical, 11)
                        .background(.white, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if store.facts.count > 6 { SearchField(text: $search, prompt: "Search memory") }
            if filtered.isEmpty {
                Empty(icon: "brain", text: store.facts.isEmpty
                      ? "Genesis hasn't remembered anything yet. Tell it “remember that…”, or add something above."
                      : "No matches.")
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(filtered) { fact in row(fact) }
                    }
                    .padding(.bottom, 30)
                }
                .scrollIndicators(.never)
            }
        }
        .padding(.horizontal, 34)
        .padding(.top, 30)
    }

    private var filtered: [Fact] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        let all = store.facts.reversed() as [Fact]
        return q.isEmpty ? all : all.filter { $0.text.lowercased().contains(q) }
    }

    private func add() {
        store.addFact(draft)
        draft = ""
    }

    @ViewBuilder private func row(_ fact: Fact) -> some View {
        FactRow(fact: fact, learned: store.learned.contains(fact.text), editing: editing == fact.id, editText: $editText,
                startEdit: { editText = fact.text; editing = fact.id },
                commit: { store.updateFact(fact, to: editText); editing = nil },
                cancel: { editing = nil },
                delete: { store.deleteFact(fact) })
    }
}

private struct FactRow: View {
    let fact: Fact
    var learned = false
    let editing: Bool
    @Binding var editText: String
    let startEdit: () -> Void
    let commit: () -> Void
    let cancel: () -> Void
    let delete: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 14) {
            Circle().fill(.white.opacity(0.5)).frame(width: 5, height: 5)
            if editing {
                TextField("", text: $editText, axis: .vertical)
                    .textFieldStyle(.plain).font(.system(size: 15))
                    .onSubmit(commit)
                    .onExitCommand(perform: cancel)
                Button("Save", action: commit).buttonStyle(.plain).font(.system(size: 13, weight: .semibold))
            } else {
                Text(fact.text).font(.system(size: 15)).textSelection(.enabled)
                if learned {
                    // Genesis picked this up from your day on its own; remove it if it's wrong.
                    Text("learned").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.muted)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(.white.opacity(0.07), in: Capsule())
                        .help("Genesis learned this from your day. Hover and delete it if it's wrong.")
                }
                Spacer(minLength: 10)
                if hover {
                    Button(action: startEdit) { Image(systemName: "pencil") }.buttonStyle(.plain).help("Edit")
                    Button(action: delete) { Image(systemName: "trash") }.buttonStyle(.plain).help("Forget this")
                } else if let added = fact.added {
                    Text(added).font(.system(size: 12)).foregroundStyle(Theme.faint)
                }
            }
        }
        .foregroundStyle(Theme.text)
        .padding(.horizontal, 18).padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(hover || editing ? Theme.cardHover : Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onHover { hover = $0 }
    }
}

// MARK: - Shared bits

struct PageHeader: View {
    let title: String
    let subtitle: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 44, weight: .semibold)).tracking(-0.8)
            Text(subtitle).font(.system(size: 15)).foregroundStyle(Theme.muted)
        }
        .padding(.top, 8)
    }
}

struct SearchField: View {
    @Binding var text: String
    let prompt: String
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.muted)
            TextField(prompt, text: $text).textFieldStyle(.plain)
        }
        .font(.system(size: 15))
        .padding(.horizontal, 16).padding(.vertical, 11)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

struct Empty: View {
    let icon: String
    let text: String
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 28)).foregroundStyle(Theme.faint)
            Text(text).font(.system(size: 15)).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 80)
    }
}

/// Markdown reply as plain text for one-line previews.
private func plain(_ markdown: String) -> String {
    markdown
        .replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
        .replacingOccurrences(of: #"[*_`#>]"#, with: "", options: .regularExpression)
        .replacingOccurrences(of: "\n", with: " ")
}

private func compact(_ n: Int) -> String {
    n >= 1000 ? String(format: "%.1fK", Double(n) / 1000) : "\(n)"
}


/// A switch that looks the same whether or not the window is in front (macOS greys out an inactive window's switches,
/// which made "on" look like "off" while you worked in another app).
struct SteadySwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 10) {
            configuration.label
            Spacer(minLength: 8)
            Capsule()
                .fill(configuration.isOn ? Color(red: 0.23, green: 0.51, blue: 0.96) : Color.white.opacity(0.18))
                .frame(width: 34, height: 20)
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle().fill(Color.white).frame(width: 16, height: 16).padding(2)
                }
                .animation(.easeOut(duration: 0.15), value: configuration.isOn)
                .onTapGesture { configuration.isOn.toggle() }
                .accessibilityElement()
                .accessibilityAddTraits(.isButton)
                .accessibilityValue(configuration.isOn ? "on" : "off")
                .accessibilityAction { configuration.isOn.toggle() }
        }
    }
}
