import SwiftUI

/// Create or edit an employee. Saving writes data/employees.json; the engine reads it on its next schedule check.
struct EmployeeEditor: View {
    let store: EmployeeStore
    let original: Employee?
    let done: (Employee.ID?) -> Void
    /// A section to open scrolled to ("permissions"): genesis://crew?edit=new&section=permissions.
    let section: String?

    @State private var draft: Employee
    @State private var timeOfDay: Date
    @State private var confirmDelete = false
    @State private var problem = ""
    @State private var showAdvanced = false

    static let icons = ["magnifyingglass", "envelope", "calendar", "chart.line.uptrend.xyaxis", "server.rack", "newspaper",
                        "film", "cart", "person.crop.circle", "lightbulb", "doc.text", "globe"]
    static let models: [(id: String, label: String)] = [
        ("claude-haiku-5-5", "Haiku: fast and light (recommended)"),
        ("claude-sonnet-5-5", "Sonnet: balanced"),
        ("claude-opus-5-5", "Opus: deepest, uses the most"),
    ]
    static let everyChoices = [15, 30, 60, 120, 240, 720]
    static let weekdays = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]

    /// Starting points for a new employee.
    static let templates: [(title: String, employee: Employee)] = [
        ("Logo designer", Employee(
            id: "", name: "Logo designer", role: "Designs simple logos and marks as SVG files.", icon: "lightbulb",
            instructions: "Keep marks simple and legible at small sizes. Use two or three flat colours. Leave an SVG for each version and a short notes file with the exact colours and the idea behind it.",
            model: "claude-haiku-5-5", capabilities: ["make"], schedule: EmployeeSchedule(kind: "manual"), notify: "important",
            limits: EmployeeLimits(maxTurns: 30, maxMinutes: 15, runsPerDay: 6), enabled: true, created: "")),
        ("UI designer", Employee(
            id: "", name: "UI designer", role: "Turns an idea into a clean one-screen interface in plain HTML and CSS.", icon: "doc.text",
            instructions: "Plain HTML, CSS and a little JavaScript, no build step and no dependencies. Readable type, generous spacing, works at phone width. Use the brand colours and logo in the folder if there are any.",
            model: "claude-haiku-5-5", capabilities: ["make"], schedule: EmployeeSchedule(kind: "manual"), notify: "important",
            limits: EmployeeLimits(maxTurns: 30, maxMinutes: 15, runsPerDay: 6), enabled: true, created: "")),
        ("Backend engineer", Employee(
            id: "", name: "Backend engineer", role: "Writes small, documented backend skeletons: an API, its data and how to run it.", icon: "server.rack",
            instructions: "Keep it minimal: one small API, its data model and a README with how to run it. Match the field names the UI already uses. You can't run code, so read it over carefully.",
            model: "claude-haiku-5-5", capabilities: ["make"], schedule: EmployeeSchedule(kind: "manual"), notify: "important",
            limits: EmployeeLimits(maxTurns: 30, maxMinutes: 15, runsPerDay: 6), enabled: true, created: "")),
        ("Researcher", Employee(
            id: "", name: "Research analyst", role: "Looks things up and reports back with sources.", icon: "magnifyingglass",
            instructions: "Keep reports short and concrete: names, numbers, dates and source links. Say how sure you are.",
            model: "claude-haiku-5-5", capabilities: ["web", "docs"], schedule: EmployeeSchedule(kind: "manual"), notify: "always",
            limits: EmployeeLimits(maxTurns: 20, maxMinutes: 10, runsPerDay: 6), enabled: true, created: "")),
        ("Inbox assistant", Employee(
            id: "", name: "Inbox triager", role: "Every morning, sums up the email that needs a reply.", icon: "envelope",
            instructions: "Look at unread email from the last day (skip promotions, social, updates and newsletters). List who needs a reply or a decision, in a line each, most urgent first, with what they need. Note what you've reported so you don't repeat it tomorrow.",
            model: "claude-haiku-5-5", capabilities: ["gmail", "calendar"], schedule: EmployeeSchedule(kind: "daily", time: "07:30"), notify: "always",
            limits: EmployeeLimits(maxTurns: 20, maxMinutes: 8, runsPerDay: 2), enabled: true, created: "")),
    ]

    init(store: EmployeeStore, original: Employee?, template: Employee? = nil, done: @escaping (Employee.ID?) -> Void, section: String? = nil) {
        self.store = store
        self.original = original
        self.done = done
        self.section = section
        // Model, notifications, limits and permissions are tucked away unless they're what you came for.
        _showAdvanced = State(initialValue: section == "permissions" || original?.permissions != nil)
        let start = original ?? template ?? Employee(
            id: "", name: "", role: "", icon: "person.crop.circle", instructions: "", model: "claude-haiku-5-5", capabilities: ["web"],
            schedule: EmployeeSchedule(kind: "manual"), notify: "important",
            limits: EmployeeLimits(maxTurns: 20, maxMinutes: 10, runsPerDay: 6), enabled: true, created: "")
        _draft = State(initialValue: start)
        let parts = (start.schedule?.time ?? "08:00").split(separator: ":").compactMap { Int($0) }
        _timeOfDay = State(initialValue: Calendar.current.date(bySettingHour: parts.first ?? 8, minute: parts.count > 1 ? parts[1] : 0, second: 0, of: Date()) ?? Date())
    }

    var body: some View {
        ScrollViewReader { scroller in
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Button { done(original?.id) } label: {
                    Label(original == nil ? "Crew" : original!.name, systemImage: "chevron.left")
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.muted)
                }
                .buttonStyle(.plain)
                .padding(.top, 8)

                Text(original == nil ? "New crew member" : "Edit \(original!.name)").font(.system(size: 34, weight: .semibold)).tracking(-0.6)

                if original == nil {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Start from").font(.system(size: 13)).foregroundStyle(Theme.muted)
                        ScrollView(.horizontal) {
                            HStack(spacing: 8) {
                                ForEach(Self.templates, id: \.title) { t in
                                    RoundButton(title: t.title, filled: false) { apply(t.employee) }
                                }
                            }
                        }
                        .scrollIndicators(.never)
                    }
                }

                section("Who") {
                    field("Name", text: $draft.name, prompt: "e.g. Research analyst")
                    field("Role", text: $draft.role, prompt: "One line: what they do for you")
                    HStack(spacing: 8) {
                        ForEach(Self.icons, id: \.self) { icon in
                            Button { draft.icon = icon } label: {
                                Image(systemName: icon).font(.system(size: 15))
                                    .frame(width: 38, height: 38)
                                    .background(draft.icon == icon ? .white.opacity(0.18) : .white.opacity(0.05), in: Circle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Icon \(icon)")
                        }
                    }
                }

                section("Instructions", note: "What the job is, how you like it done, what to leave out. Scheduled runs follow these.") {
                    TextEditor(text: $draft.instructions)
                        .font(.system(size: 14.5)).scrollContentBackground(.hidden)
                        .frame(minHeight: 110)
                        .padding(10)
                        .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .accessibilityLabel("Instructions")
                }

                section("Sources", note: "Sites, feeds or searches it checks every run, as well as any it finds itself. Optional.") {
                    ChipEditor(words: Binding(get: { draft.sources ?? [] }, set: { draft.sources = $0.isEmpty ? nil : $0 }),
                               placeholder: "Add a site or search, e.g. techcabal.com")
                }

                section("How it browses", note: "For websites. Your browser suits sites that need your login or turn automated browsers away.") {
                    Picker("", selection: browsing) {
                        Text("Doesn't browse").tag("none")
                        Text("Its own browser (background, not signed in)").tag("own")
                        Text("Your browser on screen (your profile and logins, only while you're away)").tag("screen")
                    }
                    .pickerStyle(.radioGroup).labelsHidden()
                    if browsing.wrappedValue == "screen" {
                        let profiles = ChromeProfiles.all()
                        if ChromeProfiles.blocked {
                            Text(profiles.isEmpty
                                 ? "macOS isn't letting Genesis see your Chrome profiles. Turn on Genesis in System Settings → Privacy & Security → Full Disk Access, then reopen Genesis."
                                 : "Showing the saved list: macOS isn't letting Genesis read Chrome's right now. Full Disk Access for Genesis (Privacy & Security) keeps it current.")
                                .font(.system(size: 12.5)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                        }
                        if profiles.isEmpty {
                            if !ChromeProfiles.blocked { Text("Google Chrome isn't installed.").font(.system(size: 12.5)).foregroundStyle(.orange) }
                        } else {
                            Picker("Chrome profile", selection: Binding(get: { draft.chromeProfile ?? "" }, set: { draft.chromeProfile = $0 })) {
                                if draft.chromeProfile == nil { Text("Choose…").tag("") }
                                ForEach(profiles, id: \.dir) { p in Text(p.account.map { "\(p.name) (\($0))" } ?? p.name).tag(p.dir) }
                            }
                            .frame(maxWidth: 360)
                            Text("It opens its own windows in that profile, signed in where you are, and uses them only while you're away from the Mac. It won't touch your other windows.")
                                .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                        }
                    }
                }

                section("Can use", note: "Reading runs without asking. What it may change on its own is under Permissions below.") {
                    ForEach(EmployeeStore.capabilities.filter { $0.id != "browser" }, id: \.id) { cap in
                        Toggle(isOn: Binding(
                            get: { draft.capabilities.contains(cap.id) },
                            set: { on in
                                draft.capabilities.removeAll { $0 == cap.id }
                                if on { draft.capabilities.append(cap.id) }
                            })) {
                            Label(cap.label, systemImage: cap.icon).font(.system(size: 14))
                        }
                        .toggleStyle(.switch).controlSize(.small)
                        .accessibilityLabel(cap.label)
                    }
                }

                Button {
                    withAnimation(.easeOut(duration: 0.18)) { showAdvanced.toggle() }
                } label: {
                    Label(showAdvanced ? "Fewer options" : "More options: model, notifications, limits and permissions",
                          systemImage: showAdvanced ? "chevron.up" : "chevron.down")
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted)
                }
                .buttonStyle(.plain)

                if showAdvanced {
                section("Permissions", note: "Same as Settings → Crew unless you pick otherwise for this member.") {
                    let base = GenesisSettings.crewPolicy(root: store.root)
                    ForEach(GenesisSettings.crewActions) { action in
                        HStack(spacing: 12) {
                            Image(systemName: action.icon).foregroundStyle(Theme.muted).frame(width: 18)
                            Text(action.label).font(.system(size: 14))
                            Spacer()
                            if action.locked {
                                Label("Always asks", systemImage: "lock.fill")
                                    .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.muted)
                            } else {
                                Picker(action.label, selection: Binding(
                                    get: { draft.permissions?[action.id] ?? "" },
                                    set: { v in
                                        var p = draft.permissions ?? [:]
                                        p[action.id] = v.isEmpty ? nil : v
                                        draft.permissions = p.isEmpty ? nil : p
                                    })) {
                                    Text("As in Settings (\(GenesisSettings.verdicts.first { $0.id == base[action.id] }?.label.lowercased() ?? "ask first"))").tag("")
                                    ForEach(GenesisSettings.verdicts, id: \.id) { Text($0.label).tag($0.id) }
                                }
                                .labelsHidden().frame(width: 230)
                            }
                        }
                    }
                }
                .id("permissions")

                }

                section("When") {
                    Picker("", selection: kind) {
                        Text("On request").tag("manual")
                        Text("Every day").tag("daily")
                        Text("Some days").tag("weekly")
                        Text("Every few hours").tag("every")
                    }
                    .pickerStyle(.segmented).labelsHidden()
                    switch kind.wrappedValue {
                    case "daily", "weekly":
                        if kind.wrappedValue == "weekly" {
                            HStack(spacing: 6) {
                                ForEach(Self.weekdays, id: \.self) { day in
                                    let on = draft.schedule?.days?.contains(day) ?? false
                                    Button { toggleDay(day) } label: {
                                        Text(day.prefix(3)).font(.system(size: 13, weight: .medium))
                                            .padding(.horizontal, 12).padding(.vertical, 7)
                                            .background(on ? .white.opacity(0.2) : .white.opacity(0.05), in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(day)
                                    .accessibilityAddTraits(on ? .isSelected : [])
                                }
                            }
                        }
                        DatePicker("At", selection: $timeOfDay, displayedComponents: .hourAndMinute).frame(width: 160)
                        if let more = draft.schedule?.times?.dropFirst(), !more.isEmpty {
                            Text("Also at \(more.joined(separator: ", ")).").font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                        }
                    case "every":
                        Picker("Every", selection: Binding(get: { draft.schedule?.minutes ?? 60 }, set: { draft.schedule?.minutes = $0 })) {
                            ForEach(Self.everyChoices, id: \.self) { m in
                                Text(EmployeeSchedule(kind: "every", minutes: m).label.replacingOccurrences(of: "Every ", with: "")).tag(m)
                            }
                        }
                        .frame(width: 220)
                    default:
                        Text("Runs only when you give it a task (here, by voice or on Telegram).").font(.system(size: 13)).foregroundStyle(Theme.muted)
                    }
                }

                if showAdvanced {
                section("How") {
                    Picker("Thinks with", selection: Binding(get: { draft.model ?? "claude-haiku-5-5" }, set: { draft.model = $0 })) {
                        ForEach(Self.models, id: \.id) { Text($0.label).tag($0.id) }
                    }
                    .frame(width: 420)
                    .accessibilityLabel("Thinks with")
                    Picker("Tells you", selection: Binding(get: { draft.notify ?? "important" }, set: { draft.notify = $0 })) {
                        Text("After every run").tag("always")
                        Text("Only when it needs you").tag("important")
                        Text("Never (check here)").tag("never")
                    }
                    .frame(width: 420)
                    .accessibilityLabel("Tells you")
                    Stepper("Up to \(draft.limits?.runsPerDay ?? 6) runs a day", value: limit(\.runsPerDay, 6), in: 1...24)
                    Stepper("Up to \(draft.limits?.maxMinutes ?? 10) minutes a run", value: limit(\.maxMinutes, 10), in: 2...30)
                }
                }

                if !problem.isEmpty {
                    Text(problem).font(.system(size: 13)).foregroundStyle(.orange)
                }
                HStack(spacing: 10) {
                    RoundButton(title: original == nil ? "Add to the crew" : "Save", filled: true) { save() }
                    RoundButton(title: "Cancel", filled: false) { done(original?.id) }
                    Spacer()
                    if original != nil {
                        Button("Remove from the crew", role: .destructive) { confirmDelete = true }
                            .buttonStyle(.plain).font(.system(size: 13, weight: .medium)).foregroundStyle(.red.opacity(0.85))
                    }
                }
            }
            .padding(.horizontal, 34)
            .padding(.top, 30)
            .padding(.bottom, 40)
        }
        .scrollIndicators(.never)
        .task {
            guard let section else { return }
            try? await Task.sleep(for: .milliseconds(200))
            withAnimation(.easeOut(duration: 0.25)) { scroller.scrollTo(section, anchor: .top) }
        }
        }
        .confirmationDialog("Remove \(original?.name ?? "this crew member") from the crew?", isPresented: $confirmDelete) {
            Button("Delete, with its notes and work history", role: .destructive) {
                if let original { store.delete(original.id) }
                done(nil)
            }
        }
    }

    // MARK: Bits

    private var kind: Binding<String> {
        Binding(get: { draft.schedule?.kind ?? "manual" }, set: { k in
            var s = draft.schedule ?? EmployeeSchedule(kind: k)
            s.kind = k
            if k == "weekly", (s.days ?? []).isEmpty { s.days = ["Monday"] }
            if k == "every", s.minutes == nil { s.minutes = 60 }
            draft.schedule = s
        })
    }

    private func toggleDay(_ day: String) {
        var days = draft.schedule?.days ?? []
        if days.contains(day) { days.removeAll { $0 == day } } else { days.append(day) }
        draft.schedule?.days = Self.weekdays.filter(days.contains)
    }

    private func limit(_ key: WritableKeyPath<EmployeeLimits, Int?>, _ fallback: Int) -> Binding<Int> {
        Binding(get: { draft.limits?[keyPath: key] ?? fallback }, set: { v in
            var l = draft.limits ?? EmployeeLimits()
            l[keyPath: key] = v
            draft.limits = l
        })
    }

    private func apply(_ template: Employee) {
        draft = template
        let parts = (template.schedule?.time ?? "08:00").split(separator: ":").compactMap { Int($0) }
        timeOfDay = Calendar.current.date(bySettingHour: parts.first ?? 8, minute: parts.count > 1 ? parts[1] : 0, second: 0, of: Date()) ?? Date()
    }

    /// "none", "own" or "screen": its own browser is the "browser" capability; your browser is the screen plus a Chrome profile.
    private var browsing: Binding<String> {
        Binding(
            get: { draft.browsing == "screen" ? "screen" : draft.capabilities.contains("browser") ? "own" : "none" },
            set: { how in
                let wasScreen = draft.browsing == "screen"
                draft.capabilities.removeAll { $0 == "browser" || (wasScreen && how != "screen" && $0 == "screen") }
                switch how {
                case "own":
                    draft.capabilities.append("browser"); draft.browsing = "own"; draft.chromeProfile = nil
                case "screen":
                    if !draft.capabilities.contains("screen") { draft.capabilities.append("screen") }
                    draft.browsing = "screen"
                    if draft.chromeProfile == nil { draft.chromeProfile = ChromeProfiles.lastUsed() }
                    // Only while you're away anyway; on "ask", every scheduled run would first ask for the screen.
                    if draft.permissions?["screen"] == nil { draft.permissions = (draft.permissions ?? [:]).merging(["screen": "allow"]) { a, _ in a } }
                default:
                    draft.browsing = nil; draft.chromeProfile = nil
                }
                if wasScreen && how != "screen", draft.permissions?["screen"] == "allow" {
                    draft.permissions?.removeValue(forKey: "screen")
                    if draft.permissions?.isEmpty == true { draft.permissions = nil }
                }
            })
    }

    private func save() {
        var e = draft
        if e.browsing == "screen", (e.chromeProfile ?? "").isEmpty { problem = "Pick which Chrome profile it uses."; return }
        e.name = e.name.trimmingCharacters(in: .whitespacesAndNewlines)
        e.role = e.role.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !e.name.isEmpty else { problem = "Give them a name."; return }
        guard !e.role.isEmpty else { problem = "Say in a line what they do."; return }
        if store.employees.contains(where: { $0.name.lowercased() == e.name.lowercased() && $0.id != original?.id }) {
            problem = "Your crew already has a member called \(e.name)."
            return
        }
        if var s = e.schedule, s.kind == "daily" || s.kind == "weekly" {
            let c = Calendar.current.dateComponents([.hour, .minute], from: timeOfDay)
            s.time = String(format: "%02d:%02d", c.hour ?? 8, c.minute ?? 0)
            if var times = s.times, !times.isEmpty { times[0] = s.time!; s.times = times } // the other times stay as they are
            if s.kind == "weekly", (s.days ?? []).isEmpty { problem = "Pick at least one day."; return }
            e.schedule = s
        }
        done(store.save(e, isNew: original == nil))
    }

    private func field(_ label: String, text: Binding<String>, prompt: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.muted)
            TextField(prompt, text: text).textFieldStyle(.plain).font(.system(size: 15))
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private func section<Content: View>(_ title: String, note: String? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 16, weight: .semibold))
                if let note { Text(note).font(.system(size: 12.5)).foregroundStyle(Theme.muted) }
            }
            content()
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

/// A fully rounded button: filled (white) for the main action, outlined for the rest.
struct RoundButton: View {
    let title: String
    var filled = true
    var icon: String? = nil
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon) }
                Text(title)
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(filled ? Color.black : Theme.text)
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(filled ? Color.white : Color.white.opacity(0.08), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}
