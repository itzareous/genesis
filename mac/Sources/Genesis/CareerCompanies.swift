import AppKit
import SwiftUI

// The Career page's Companies tab (companies the crew found: just funded, new in YC; how to apply; who decides there)
// and its About you tab (the map of the owner that tailored resumes and notes are built from). The engine writes
// companies.json and about.json (src/career/companies.ts, about.ts); every change here goes through it.

struct CareerCompany: Codable, Identifiable, Hashable {
    struct Role: Codable, Hashable { var title: String; var url: String? }
    struct Apply: Codable, Hashable { var how: String; var url: String?; var board: String?; var roles: [Role] }
    struct Draft: Codable, Hashable { var subject: String; var body: String; var at: String }
    struct Person: Codable, Hashable {
        var name: String
        var title: String
        var email: String?
        var emailSource: String?
        var `where`: String?
        var linkedin: String?
        var draft: Draft?
    }
    var id: String
    var name: String
    var website: String
    var what: String
    var location: String?
    var found: String
    var news: String
    var newsUrl: String?
    var newsDate: String?
    var fit: Int
    var why: String
    var apply: Apply
    var people: [Person]
    var status: String
    var feedback: String?
    var foundBy: String?
    var foundAt: String
    var updatedAt: String
}

struct CareerAbout: Codable, Equatable {
    struct Item: Codable, Hashable, Identifiable {
        var id: String
        var kind: String
        var text: String
        var evidence: String?
        var source: String
        var added: String
        var learned: String?
        var confirmed: Bool
    }
    var items: [Item] = []
    var answers: [String: String] = [:]
    var builtAt: String?

    /// The engine's ABOUT_KINDS, in order.
    static let kinds: [(key: String, label: String, icon: String)] = [
        ("strength", "What you're good at", "star"),
        ("skill", "Skills", "hammer"),
        ("style", "How you work", "figure.walk"),
        ("trait", "Personality", "person"),
        ("value", "What matters to you", "heart"),
        ("story", "Stories worth telling", "text.book.closed"),
        ("interest", "Interests", "sparkles"),
        ("goal", "Where you're heading", "arrow.up.right"),
    ]
    /// The engine's ABOUT_QUESTIONS, in order.
    static let questions: [(key: String, label: String)] = [
        ("comeTo", "What do people come to you for?"),
        ("proud", "The piece of work you're proudest of, and why"),
        ("energy", "What kind of work gives you energy, and what drains you?"),
        ("style", "How do you work best (alone or in a team, pace, structure)?"),
        ("learning", "What are you learning right now?"),
        ("next", "What do you want your next role to let you do?"),
        ("different", "What makes you different from others with a similar resume?"),
    ]
}

private func open(_ link: String?) {
    guard let link, let url = URL(string: link.hasPrefix("http") || link.hasPrefix("mailto:") ? link : "https://\(link)") else { return }
    NSWorkspace.shared.open(url)
}

private func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 10) { content() }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
}

// MARK: - Companies

struct CompaniesSection: View {
    let model: Genesis
    let store: CareerStore
    let crew: EmployeeStore
    let nav: DashboardNav
    @AppStorage("careerCompanyFilter") private var filter = "new"
    @State private var adding = false
    @State private var newSite = ""
    @State private var newName = ""

    private static let filters: [(String, String)] = [("new", "New"), ("interested", "Interested"), ("reached out", "Reached out"), ("replied", "Replied"), ("skipped", "Skipped"), ("all", "All")]

    private var shown: [CareerCompany] {
        let list = filter == "all" ? store.companies : store.companies.filter { $0.status == filter }
        return filter == "new" ? list.sorted { $0.fit > $1.fit } : list.sorted { $0.updatedAt > $1.updatedAt }
    }

    /// The crew members who work this list: the scout first.
    private var members: [Employee] {
        crew.employees.filter { $0.capabilities.contains("companies") }
            .sorted { ($0.id == "company-scout" ? 0 : 1, $0.name) < ($1.id == "company-scout" ? 0 : 1, $1.name) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Your crew finds companies that just raised money or joined Y Combinator, how to apply on their own site, and who decides there. The list grows with every run. You reach out yourself: Genesis drafts a note, never sends one.")
                .font(.system(size: 13)).foregroundStyle(Theme.muted)
            if members.isEmpty {
                card {
                    Text("No crew member researches companies yet. Give one “Research companies for your job search” on the Crew page.").font(.system(size: 13))
                }
            }
            ForEach(members) { CrewPanel(member: $0, crew: crew, model: model, nav: nav) }
            HStack(spacing: 6) {
                ForEach(Self.filters, id: \.0) { f in
                    let n = f.0 == "all" ? store.companies.count : store.companies.filter { $0.status == f.0 }.count
                    Button { filter = f.0 } label: {
                        Text(n > 0 ? "\(f.1) \(n)" : f.1).font(.system(size: 13, weight: .medium))
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(filter == f.0 ? Color.white.opacity(0.14) : Color.clear, in: Capsule())
                            .foregroundStyle(filter == f.0 ? Theme.text : Theme.muted)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                Button { adding.toggle() } label: { Label("Add a company", systemImage: "plus") }.buttonStyle(.plain).font(.system(size: 13)).foregroundStyle(Theme.muted)
            }
            if adding {
                card {
                    HStack(spacing: 10) {
                        field("Website, e.g. acme.com", $newSite)
                        field("Name", $newName)
                        RoundButton(title: "Add", icon: "plus") {
                            model.careerCompanyEdit(newSite, "add", ["name": newName])
                            newSite = ""; newName = ""; adding = false; filter = "new"
                        }
                        .disabled(newSite.trimmingCharacters(in: .whitespaces).count < 4)
                    }
                    Text("Then press Find people on it: the Outreach finder looks up who decides there and how to apply.").font(.system(size: 12)).foregroundStyle(Theme.faint)
                }
            }
            if shown.isEmpty {
                Empty(icon: "building.2", text: store.companies.isEmpty
                      ? "No companies yet. Press Run now on the scout above, or wait for its next run."
                      : "Nothing here.")
            } else {
                LazyVStack(spacing: 12) { ForEach(shown) { CompanyCard(company: $0, model: model) } }
            }
        }
    }
}

private func field(_ prompt: String, _ text: Binding<String>, axis: Axis = .horizontal) -> some View {
    TextField(prompt, text: text, axis: axis).lineLimit(axis == .vertical ? 1...6 : 1...1)
        .textFieldStyle(.plain).font(.system(size: 13)).padding(8)
        .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
}

/// A crew member who works the list: what it's doing, its last result and runs, a one-off task, its sources and instructions.
private struct CrewPanel: View {
    let member: Employee
    let crew: EmployeeStore
    let model: Genesis
    let nav: DashboardNav
    @State private var task = ""
    @State private var showRuns = false
    @State private var showSources = false

    private var runs: [EmployeeRun] { crew.runs(of: member.id) }
    private var current: EmployeeRun? { runs.first { ["queued", "running"].contains($0.status) } }
    private var last: EmployeeRun? { runs.first { !["queued", "running"].contains($0.status) } }

    var body: some View {
        card {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: member.symbol).font(.system(size: 18)).frame(width: 36, height: 36)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(member.name).font(.system(size: 16, weight: .semibold))
                        Text(member.isOn ? (member.schedule?.label ?? "On request") : "Paused").font(.system(size: 12)).foregroundStyle(Theme.muted)
                    }
                    Text(member.role).font(.system(size: 13)).foregroundStyle(Theme.muted)
                }
                Spacer()
                Button("Edit instructions") { nav.editorSection = nil; nav.editing = member.id; nav.page = .employees }
                    .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            if let r = current {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(r.status == "queued" ? "Waiting its turn…" : (r.screenWaiting ?? "Working: \(r.task.count > 90 ? String(r.task.prefix(90)) + "…" : r.task)"))
                        .font(.system(size: 13))
                }
            } else if let r = last {
                VStack(alignment: .leading, spacing: 3) {
                    Text(r.summary ?? r.status.capitalized).font(.system(size: 13, weight: .medium))
                    Text("Last run \(relative(r.endedAt ?? r.queuedAt))").font(.system(size: 12)).foregroundStyle(Theme.faint)
                }
            } else {
                Text("Hasn't run yet.").font(.system(size: 13)).foregroundStyle(Theme.muted)
            }
            HStack(spacing: 10) {
                field(member.id == "company-scout" ? "Give it a one-off task (optional), e.g. “look only at fintech raises in Africa this month”"
                      : "Give it a one-off task (optional), e.g. “find who to write to at acme.com”", $task)
                RoundButton(title: "Run now", icon: "play.fill") { model.runEmployee(member.id, task: task); task = "" }
                    .disabled(current != nil).opacity(current != nil ? 0.5 : 1)
            }
            HStack(spacing: 14) {
                Button { withAnimation(.easeOut(duration: 0.18)) { showSources.toggle() } } label: {
                    Label("Sources (\(member.sources?.count ?? 0))", systemImage: showSources ? "chevron.up" : "chevron.down")
                }
                Button { withAnimation(.easeOut(duration: 0.18)) { showRuns.toggle() } } label: {
                    Label("Runs and reports (\(runs.count))", systemImage: showRuns ? "chevron.up" : "chevron.down")
                }
                Button { nav.employee = member.id; nav.page = .employees } label: { Label("On the Crew page", systemImage: "arrow.up.forward") }
            }
            .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Theme.muted)
            if showSources {
                Text("Checked every run, as well as anything it finds itself.").font(.system(size: 12)).foregroundStyle(Theme.faint)
                ChipEditor(words: Binding(get: { member.sources ?? [] }, set: { v in
                    var e = member
                    e.sources = v.isEmpty ? nil : v
                    crew.save(e, isNew: false)
                }), placeholder: "Add a site or search, e.g. techcabal.com")
            }
            if showRuns {
                RunList(runs: Array(runs.prefix(8)), showEmployee: false)
            }
        }
    }

    private func relative(_ iso: String) -> String {
        guard let d = ISO8601DateFormatter.withFraction.date(from: iso) ?? ISO8601DateFormatter().date(from: iso) else { return "" }
        return d.formatted(.relative(presentation: .named))
    }
}

private struct CompanyCard: View {
    let company: CareerCompany
    let model: Genesis
    @State private var hover = false
    @State private var editing = false
    @State private var addingPerson = false

    private static let statuses: [(String, String)] = [("interested", "Interested"), ("reached out", "Reached out"), ("replied", "Replied"), ("skipped", "Skipped"), ("new", "New")]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 14) {
                Text("\(company.fit)")
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                    .frame(width: 46, height: 46)
                    .background(fitColor.opacity(0.18), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .foregroundStyle(fitColor)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(company.name).font(.system(size: 16, weight: .semibold))
                        Text(company.found == "yc" ? "Y Combinator" : company.found == "funding" ? "Just raised" : "Growing")
                            .font(.system(size: 11, weight: .semibold)).padding(.horizontal, 8).padding(.vertical, 2)
                            .background(Color.white.opacity(0.09), in: Capsule()).foregroundStyle(Theme.muted)
                    }
                    Text([company.what, company.location].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · "))
                        .font(.system(size: 13)).foregroundStyle(Theme.muted)
                }
                Spacer()
                if company.status != "new" { statusMenu }
            }
            Button { open(company.newsUrl) } label: {
                Label(company.news, systemImage: company.found == "yc" ? "flame" : "banknote").font(.system(size: 13)).multilineTextAlignment(.leading)
            }
            .buttonStyle(.plain).disabled(company.newsUrl == nil)
            Text(company.why).font(.system(size: 14)).lineSpacing(2)
            if let notes = company.feedback, !editing {
                Label(notes, systemImage: "note.text").font(.system(size: 13)).foregroundStyle(Theme.muted)
            }
            if editing { CompanyEditor(company: company, model: model) { editing = false } }

            VStack(alignment: .leading, spacing: 6) {
                Text("How to apply").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted)
                HStack(spacing: 8) {
                    Text(company.apply.how).font(.system(size: 13))
                    if company.apply.url != nil {
                        Button { open(company.apply.url) } label: { Image(systemName: "arrow.up.forward.square") }.buttonStyle(.plain).foregroundStyle(Theme.muted)
                    }
                }
                ForEach(company.apply.roles, id: \.self) { r in
                    Button { open(r.url ?? company.apply.url) } label: { Label(r.title, systemImage: "briefcase").font(.system(size: 13)) }
                        .buttonStyle(.plain)
                }
            }

            if !company.people.isEmpty || addingPerson {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Who decides").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted)
                    ForEach(company.people, id: \.name) { PersonRow(person: $0, company: company, model: model) }
                    if addingPerson { PersonEditor(person: nil, company: company, model: model) { addingPerson = false } }
                }
            }

            HStack(spacing: 12) {
                Button { open(company.website) } label: { Label(company.id, systemImage: "globe") }.buttonStyle(.plain).foregroundStyle(Theme.muted)
                if let by = company.foundBy { Text(by == "you" ? "Added by you" : "Found by \(by)").foregroundStyle(Theme.faint) }
                Button(editing ? "Done" : "Edit") { editing.toggle() }.buttonStyle(.plain).foregroundStyle(Theme.muted)
                Button("Add a person") { addingPerson = true }.buttonStyle(.plain).foregroundStyle(Theme.muted)
                Spacer()
                RoundButton(title: company.people.isEmpty ? "Find people" : "Find more people", filled: false, icon: "person.2") { model.careerCompany(company.id, "people") }
                if company.status == "new" {
                    RoundButton(title: "Skip", filled: false, icon: "hand.thumbsdown") { model.careerCompany(company.id, "skipped") }
                    RoundButton(title: "Interested", icon: "hand.thumbsup") { model.careerCompany(company.id, "interested") }
                }
            }
            .font(.system(size: 12))
        }
        .padding(18)
        .background(hover ? Theme.cardHover : Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onHover { hover = $0 }
    }

    private var statusMenu: some View {
        Menu {
            ForEach(Self.statuses, id: \.0) { s in Button(s.1) { model.careerCompany(company.id, s.0) } }
        } label: {
            Text(Self.statuses.first { $0.0 == company.status }?.1 ?? company.status.capitalized).font(.system(size: 12, weight: .semibold))
        }
        .menuStyle(.borderlessButton).fixedSize()
    }

    private var fitColor: Color { company.fit >= 85 ? .green : company.fit >= 70 ? Color(red: 0.36, green: 0.88, blue: 1) : .orange }
}

private struct PersonRow: View {
    let person: CareerCompany.Person
    let company: CareerCompany
    let model: Genesis
    @State private var showDraft = false
    @State private var editing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(person.name).font(.system(size: 14, weight: .medium))
                    Text(person.title).font(.system(size: 12)).foregroundStyle(Theme.muted)
                }
                Spacer()
                if let email = person.email {
                    Button { copy(email) } label: {
                        HStack(spacing: 4) {
                            Text(email)
                            if person.emailSource == "you" { Text("yours").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.muted) }
                            if person.emailSource == "guess" { Text("guess").font(.system(size: 10, weight: .semibold)).foregroundStyle(.orange) }
                            Image(systemName: "doc.on.doc").font(.system(size: 10))
                        }
                    }
                    .buttonStyle(.plain).font(.system(size: 12))
                    .help(person.emailSource == "guess" ? "Guessed from the company's address pattern, not checked. Copy" : "Found at \(person.where ?? "a public page"). Copy")
                }
                Button { editing.toggle() } label: { Image(systemName: "pencil") }.buttonStyle(.plain).foregroundStyle(Theme.muted).help("Edit")
                if person.linkedin != nil {
                    Button { open(person.linkedin) } label: { Image(systemName: "link") }.buttonStyle(.plain).foregroundStyle(Theme.muted).help("Their public profile")
                }
                if person.draft != nil {
                    Button(showDraft ? "Hide note" : "Note") { showDraft.toggle() }.buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Theme.muted)
                }
                Button(person.draft == nil ? "Write a note" : "Rewrite") { model.careerCompany(company.id, "draft", person: person.name); showDraft = true }
                    .buttonStyle(.plain).font(.system(size: 12, weight: .semibold))
            }
            if editing { PersonEditor(person: person, company: company, model: model) { editing = false } }
            if showDraft, let d = person.draft {
                VStack(alignment: .leading, spacing: 8) {
                    Text(d.subject).font(.system(size: 13, weight: .semibold))
                    Text(d.body).font(.system(size: 13)).textSelection(.enabled).lineSpacing(2)
                    HStack(spacing: 10) {
                        Spacer()
                        RoundButton(title: "Copy", filled: false, icon: "doc.on.doc") { copy("\(d.subject)\n\n\(d.body)") }
                        if let email = person.email {
                            RoundButton(title: "Open in Mail", icon: "envelope") { mail(email, d) }
                        }
                    }
                    if let email = person.email {
                        Text("Mail opens with this as a draft to \(email). Read it, then send it yourself; afterwards mark the company Reached out.")
                            .font(.system(size: 11)).foregroundStyle(Theme.faint)
                    }
                }
                .padding(12)
                .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }

    private func mail(_ to: String, _ d: CareerCompany.Draft) {
        var c = URLComponents()
        c.scheme = "mailto"
        c.path = to
        c.queryItems = [URLQueryItem(name: "subject", value: d.subject), URLQueryItem(name: "body", value: d.body)]
        if let url = c.url { NSWorkspace.shared.open(url) }
    }
}

/// The owner's edits to a company: what it is, fit, how to apply, their notes; or removing it.
private struct CompanyEditor: View {
    let company: CareerCompany
    let model: Genesis
    let done: () -> Void
    @State private var name = ""
    @State private var what = ""
    @State private var location = ""
    @State private var fit = 70.0
    @State private var why = ""
    @State private var applyHow = ""
    @State private var applyUrl = ""
    @State private var notes = ""
    @State private var confirmRemove = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            row("Name") { field("", $name) }
            row("What they do") { field("", $what) }
            row("Where") { field("e.g. Berlin, remote", $location) }
            row("Fit \(Int(fit))") { Slider(value: $fit, in: 0...100, step: 1) }
            row("Why") { field("", $why, axis: .vertical) }
            row("How to apply") { field("", $applyHow) }
            row("Apply link") { field("https://…", $applyUrl) }
            row("Your notes") { field("Anything to remember: who you know there, what you sent, when to follow up", $notes, axis: .vertical) }
            HStack {
                Button(confirmRemove ? "Remove \(company.name) for good?" : "Remove from the list") {
                    if confirmRemove { model.careerCompanyEdit(company.id, "remove"); done() } else { confirmRemove = true }
                }
                .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(confirmRemove ? .orange : Theme.muted)
                Spacer()
                Button("Cancel", action: done).buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Theme.muted)
                RoundButton(title: "Save", icon: "checkmark") {
                    model.careerCompanyEdit(company.id, "edit", ["name": name, "what": what, "location": location, "fit": Int(fit), "why": why,
                                                                 "applyHow": applyHow, "applyUrl": applyUrl, "notes": notes])
                    done()
                }
            }
        }
        .padding(12)
        .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onAppear {
            name = company.name; what = company.what; location = company.location ?? ""; fit = Double(company.fit); why = company.why
            applyHow = company.apply.how; applyUrl = company.apply.url ?? ""; notes = company.feedback ?? ""
        }
    }

    private func row<Content: View>(_ label: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label).font(.system(size: 12)).foregroundStyle(Theme.muted).frame(width: 96, alignment: .leading)
            content()
        }
    }
}

/// Add a person at a company, or change or remove one.
private struct PersonEditor: View {
    let person: CareerCompany.Person?
    let company: CareerCompany
    let model: Genesis
    let done: () -> Void
    @State private var name = ""
    @State private var title = ""
    @State private var email = ""
    @State private var linkedin = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) { field("Name", $name); field("Title, e.g. CEO", $title) }
            HStack(spacing: 8) { field("Email", $email); field("Profile link (LinkedIn, X…)", $linkedin) }
            HStack {
                if let person {
                    Button("Remove \(person.name)") { model.careerCompanyEdit(company.id, "removePerson", was: person.name); done() }
                        .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(.orange)
                }
                Spacer()
                Button("Cancel", action: done).buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Theme.muted)
                RoundButton(title: "Save", icon: "checkmark") {
                    model.careerCompanyEdit(company.id, "person", ["name": name, "title": title, "email": email, "linkedin": linkedin], was: person?.name ?? "")
                    done()
                }
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(12)
        .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onAppear {
            name = person?.name ?? ""; title = person?.title ?? ""; email = person?.email ?? ""; linkedin = person?.linkedin ?? ""
        }
    }
}

// MARK: - About you

struct AboutSection: View {
    let model: Genesis
    let store: CareerStore
    @State private var answers: [String: String] = [:]
    @State private var adding: [String: String] = [:]

    private var suggestions: [CareerAbout.Item] { store.about.items.filter { !$0.confirmed } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            card {
                HStack(alignment: .top, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Your map").font(.system(size: 18, weight: .semibold))
                        Text("What your resume can't say: what you're good at, skills you're picking up, how you work, stories worth telling. Tailored resumes, cover letters and notes to founders lead with these. Only what you keep is used.")
                            .font(.system(size: 13)).foregroundStyle(Theme.muted)
                        Text("Tell Genesis too: “add to my map that I've learned SwiftUI”.").font(.system(size: 12)).foregroundStyle(Theme.faint)
                    }
                    Spacer()
                    RoundButton(title: "Suggest from what Genesis knows", icon: "sparkles") { model.careerAbout("build") }
                }
            }
            if !suggestions.isEmpty {
                card {
                    Text("Suggestions (\(suggestions.count))").font(.system(size: 16, weight: .semibold))
                    Text("Keep what's true about you; remove the rest.").font(.system(size: 12)).foregroundStyle(Theme.muted)
                    ForEach(suggestions) { item in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: CareerAbout.kinds.first { $0.key == item.kind }?.icon ?? "circle").foregroundStyle(Theme.muted).frame(width: 18)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.text).font(.system(size: 14))
                                Text([CareerAbout.kinds.first { $0.key == item.kind }?.label, item.evidence, "from \(item.source)"].compactMap { $0 }.joined(separator: " · "))
                                    .font(.system(size: 12)).foregroundStyle(Theme.muted)
                            }
                            Spacer()
                            Button { model.careerAbout("remove", ["id": item.id]) } label: { Image(systemName: "xmark") }
                                .buttonStyle(.plain).foregroundStyle(Theme.muted).accessibilityLabel("Remove")
                            RoundButton(title: "Keep", icon: "checkmark") { model.careerAbout("keep", ["id": item.id]) }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 12, alignment: .top)], spacing: 12) {
                ForEach(CareerAbout.kinds, id: \.key) { kind in kindCard(kind) }
            }
            card {
                Text("In your own words").font(.system(size: 16, weight: .semibold))
                Text("A few questions a resume never answers. Short answers are fine.").font(.system(size: 12)).foregroundStyle(Theme.muted)
                ForEach(CareerAbout.questions, id: \.key) { q in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(q.label).font(.system(size: 13, weight: .medium))
                        TextField("", text: Binding(get: { answers[q.key] ?? store.about.answers[q.key] ?? "" }, set: { answers[q.key] = $0 }), axis: .vertical)
                            .lineLimit(1...5).textFieldStyle(.plain).padding(9)
                            .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                }
                HStack {
                    Spacer()
                    RoundButton(title: "Save answers", icon: "checkmark") {
                        for (k, v) in answers { model.careerAbout("answer", ["key": k, "value": v]) }
                        answers = [:]
                    }
                }
            }
        }
    }

    private func kindCard(_ kind: (key: String, label: String, icon: String)) -> some View {
        let items = store.about.items.filter { $0.confirmed && $0.kind == kind.key }
        return VStack(alignment: .leading, spacing: 8) {
            Label(kind.label, systemImage: kind.icon).font(.system(size: 14, weight: .semibold))
            ForEach(items) { item in
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.text).font(.system(size: 13))
                        if let e = item.evidence ?? item.learned.map({ "since \($0)" }) {
                            Text(e).font(.system(size: 11)).foregroundStyle(Theme.faint)
                        }
                    }
                    Spacer()
                    Button { model.careerAbout("remove", ["id": item.id]) } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                        .buttonStyle(.plain).foregroundStyle(Theme.muted).accessibilityLabel("Remove \(item.text)")
                }
            }
            TextField("Add…", text: Binding(get: { adding[kind.key] ?? "" }, set: { adding[kind.key] = $0 }))
                .textFieldStyle(.plain).font(.system(size: 13)).padding(8)
                .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .onSubmit {
                    let t = (adding[kind.key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty { model.careerAbout("add", ["kind": kind.key, "text": t]) }
                    adding[kind.key] = ""
                }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
