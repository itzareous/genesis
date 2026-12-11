import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - The data (data/career/, written by the engine's career agent; preferences.json is written here too)

struct CareerJob: Codable, Identifiable, Hashable {
    var id: String
    var source: String
    var sourceName: String
    var title: String
    var company: String
    var location: String
    var remote: Bool
    var type: String?
    var salary: String?
    var url: String
    var posted: String?
    var foundAt: String
    var status: String
    var score: Int
    var eligible: Bool
    var pitch: String
    var reasons: [String]
    var concerns: [String]
    var feedback: String?
    var resume: String?
    var resumePicked: Bool?
}

struct CareerProfile: Codable {
    struct Experience: Codable, Hashable { var company: String; var title: String; var location: String?; var start: String?; var end: String?; var bullets: [String]; var on: [String]? }
    struct Link: Codable, Hashable { var label: String; var url: String }
    struct Project: Codable, Hashable { var name: String; var description: String; var url: String? }
    struct School: Codable, Hashable { var school: String; var qualification: String; var dates: String? }
    /// What the owner typed on the Profile tab: wins over what the resumes say.
    struct Contact: Codable, Hashable { var email: String?; var phone: String?; var location: String? }
    var name: String
    var headline: String
    var email: String?
    var phone: String?
    var location: String?
    var links: [Link]? // as on the resumes
    var summary: String
    var experience: [Experience]
    var projects: [Project]?
    var skills: [String]
    var education: [School]?
    var certifications: [String]?
    var languages: [String]?
    var answers: [String: String]
    /// The owner's own links; one with no url means "don't use the resume's link of that kind".
    var myLinks: [Link]?
    var contact: Contact?
    var source: String?
    var updatedAt: String?

    static let empty = CareerProfile(name: "", headline: "", summary: "", experience: [], skills: [], answers: [:])

    /// The links applications use: the owner's first, then the resume's (the engine's linksFor).
    var allLinks: [Link] {
        let mine = myLinks ?? []
        let kinds = Set(mine.map { Self.kind($0).lowercased() })
        var out = mine.filter { !$0.url.trimmingCharacters(in: .whitespaces).isEmpty }
        for l in links ?? [] where !l.url.isEmpty && !kinds.contains(Self.kind(l).lowercased()) && !out.contains(where: { Self.same($0.url, l.url) }) { out.append(l) }
        return out
    }

    static let knownKinds: [(site: String, name: String)] = [("linkedin.com", "LinkedIn"), ("x.com", "X"), ("twitter.com", "X"), ("github.com", "GitHub"), ("dribbble.com", "Dribbble"), ("behance.net", "Behance"), ("figma.com", "Figma")]

    /// By its site (LinkedIn, X, GitHub…), else its label ("Website" and "Portfolio" are one kind). Same as the engine's linkKind.
    static func kind(_ l: Link) -> String {
        let raw = l.url.trimmingCharacters(in: .whitespaces)
        let host = (URL(string: raw.contains("://") ? raw : "https://\(raw)")?.host ?? "").lowercased().replacingOccurrences(of: "www.", with: "")
        for k in knownKinds where !host.isEmpty && (host == k.site || host.hasSuffix("." + k.site)) { return k.name }
        let label = l.label.trimmingCharacters(in: .whitespaces)
        for k in knownKinds where label.lowercased() == k.name.lowercased() || (k.name == "X" && label.lowercased().hasPrefix("twitter")) { return k.name }
        if label.range(of: "portfolio|website|^site$|personal site", options: [.regularExpression, .caseInsensitive]) != nil { return "Portfolio" }
        return label.isEmpty ? host : label
    }

    static func same(_ a: String, _ b: String) -> Bool {
        func n(_ s: String) -> String {
            var t = s.trimmingCharacters(in: .whitespaces).lowercased()
            for p in ["https://", "http://", "www."] where t.hasPrefix(p) { t.removeFirst(p.count) }
            while t.hasSuffix("/") { t.removeLast() }
            return t
        }
        return n(a) == n(b)
    }
}

/// One version of the owner's resume (resumes.json, written by the engine). profile.json is all of them merged.
struct CareerResume: Codable, Identifiable, Hashable {
    struct Facts: Codable, Hashable { var experience: [CareerProfile.Experience]; var skills: [String] }
    var id: String
    var name: String
    var file: String
    var original: String
    var addedAt: String
    var facts: Facts
}

struct CareerState: Codable {
    var running: Bool?
    var step: String?
    var lastRun: String?
    var lastSummary: String?
    var lastErrors: [String]?
}

/// What to look for and how the agent works (preferences.json). Unknown keys in the file are kept on save.
struct CareerPreferences {
    var enabled = true
    var roles: [String] = []
    var keywords: [String] = []
    var avoid: [String] = []
    var workTypes: [String] = ["remote", "relocation", "local", "contract"]
    var seniority = ""
    var minPay = ""
    var notes = ""
    var companies: [String] = []
    var time = "07:30"
    var matchScore = 70
    var digest = true
    var digestSize = 6
}

@MainActor @Observable
final class CareerStore {
    private(set) var jobs: [CareerJob] = []
    private(set) var profile: CareerProfile?
    private(set) var resumes: [CareerResume] = []
    private(set) var defaultResume: String?
    private(set) var state = CareerState()
    private(set) var companies: [CareerCompany] = []
    private(set) var about = CareerAbout()
    /// profile.json as it is, even with no resume yet (links and contact details typed first, e.g. in setup).
    private(set) var typed: CareerProfile?
    private(set) var bio = CareerBio()
    var prefs = CareerPreferences()
    @ObservationIgnored private let dir: URL
    @ObservationIgnored private var rawPrefs: [String: Any] = [:]

    /// The questions application forms ask (the engine's STANDARD_QUESTIONS), in order.
    static let questions: [(key: String, label: String)] = [
        ("workAuthorization", "Which countries are you authorised to work in?"),
        ("sponsorship", "Will you need visa sponsorship for a job abroad?"),
        ("relocation", "Are you open to relocating? Where?"),
        ("noticePeriod", "How soon could you start (notice period)?"),
        ("salary", "Salary expectation (full-time), with currency"),
        ("rate", "Rate for contract or freelance work"),
        ("timezone", "Your time zone and the hours you can overlap"),
        ("pronouns", "Pronouns (optional; your profile uses them)"),
    ]

    init(dataDir: URL) {
        dir = dataDir.appendingPathComponent("career")
        reload()
    }

    func reload() {
        let dec = JSONDecoder()
        struct Jobs: Codable { var jobs: [CareerJob] }
        let found = (try? dec.decode(Jobs.self, from: Data(contentsOf: dir.appendingPathComponent("jobs.json"))))?.jobs ?? []
        if found != jobs { jobs = found }
        typed = try? dec.decode(CareerProfile.self, from: Data(contentsOf: dir.appendingPathComponent("profile.json")))
        profile = typed?.experience.isEmpty == true && typed?.skills.isEmpty == true ? nil : typed // no resume (or every one removed)
        let b = (try? dec.decode(CareerBio.self, from: Data(contentsOf: dir.appendingPathComponent("bio.json")))) ?? CareerBio()
        if b != bio { bio = b }
        struct Shelf: Codable { var resumes: [CareerResume]; var defaultId: String? }
        let shelf = try? dec.decode(Shelf.self, from: Data(contentsOf: dir.appendingPathComponent("resumes.json")))
        let found2 = (shelf?.resumes ?? []).sorted { a, b in (a.id == shelf?.defaultId ? 0 : 1, a.addedAt) < (b.id == shelf?.defaultId ? 0 : 1, b.addedAt) }
        if found2 != resumes { resumes = found2 }
        defaultResume = shelf?.defaultId
        state = (try? dec.decode(CareerState.self, from: Data(contentsOf: dir.appendingPathComponent("state.json")))) ?? CareerState()
        struct Companies: Codable { var companies: [CareerCompany] }
        let comps = (try? dec.decode(Companies.self, from: Data(contentsOf: dir.appendingPathComponent("companies.json"))))?.companies ?? []
        if comps != companies { companies = comps }
        let map = (try? dec.decode(CareerAbout.self, from: Data(contentsOf: dir.appendingPathComponent("about.json")))) ?? CareerAbout()
        if map != about { about = map }
        loadPrefs()
    }

    private func loadPrefs() {
        rawPrefs = (try? JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("preferences.json")))) as? [String: Any] ?? [:]
        var p = CareerPreferences()
        p.enabled = rawPrefs["enabled"] as? Bool ?? p.enabled
        p.roles = rawPrefs["roles"] as? [String] ?? p.roles
        p.keywords = rawPrefs["keywords"] as? [String] ?? p.keywords
        p.avoid = rawPrefs["avoid"] as? [String] ?? p.avoid
        p.workTypes = rawPrefs["workTypes"] as? [String] ?? p.workTypes
        p.seniority = rawPrefs["seniority"] as? String ?? p.seniority
        p.minPay = rawPrefs["minPay"] as? String ?? p.minPay
        p.notes = rawPrefs["notes"] as? String ?? p.notes
        p.companies = rawPrefs["companies"] as? [String] ?? p.companies
        p.time = rawPrefs["time"] as? String ?? p.time
        p.matchScore = rawPrefs["matchScore"] as? Int ?? p.matchScore
        p.digest = rawPrefs["digest"] as? Bool ?? p.digest
        p.digestSize = rawPrefs["digestSize"] as? Int ?? p.digestSize
        prefs = p
    }

    func savePrefs() {
        var d = rawPrefs
        d["enabled"] = prefs.enabled
        d["roles"] = prefs.roles
        d["keywords"] = prefs.keywords
        d["avoid"] = prefs.avoid
        d["workTypes"] = prefs.workTypes
        d["seniority"] = prefs.seniority
        d["minPay"] = prefs.minPay
        d["notes"] = prefs.notes
        d["companies"] = prefs.companies
        d["time"] = prefs.time
        d["matchScore"] = prefs.matchScore
        d["digest"] = prefs.digest
        d["digestSize"] = prefs.digestSize
        rawPrefs = d
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: d, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: dir.appendingPathComponent("preferences.json"), options: .atomic)
        }
    }

    /// The owner's answers for application forms, saved into profile.json (everything else in it kept as is).
    func saveAnswer(_ key: String, _ value: String) {
        var answers = profile?.answers ?? [:]
        let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if v.isEmpty { answers.removeValue(forKey: key) } else { answers[key] = v }
        if saveInProfile("answers", answers) { profile?.answers = answers; typed?.answers = answers }
    }

    /// The owner's own links (see CareerProfile.myLinks).
    func saveLinks(_ links: [CareerProfile.Link]) {
        let raw = links.map { ["label": $0.label, "url": $0.url] }
        if saveInProfile("myLinks", raw) { profile?.myLinks = links; typed?.myLinks = links }
    }

    /// Contact details the owner typed: an empty one goes back to the resume's.
    func saveContact(_ c: CareerProfile.Contact) {
        var raw: [String: String] = [:]
        for (k, v) in [("email", c.email), ("phone", c.phone), ("location", c.location)] {
            if let v = v?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty { raw[k] = v }
        }
        if saveInProfile("contact", raw) {
            let c = CareerProfile.Contact(email: raw["email"], phone: raw["phone"], location: raw["location"])
            profile?.contact = c; typed?.contact = c
        }
    }

    /// One key of profile.json replaced, everything else in it kept as the engine wrote it.
    private func saveInProfile(_ key: String, _ value: Any) -> Bool {
        let url = dir.appendingPathComponent("profile.json")
        // No resume yet: start the file the way the engine would (emptyProfile).
        var raw = (try? JSONSerialization.jsonObject(with: Data(contentsOf: url))) as? [String: Any]
            ?? ["name": "", "headline": "", "links": [], "summary": "", "experience": [], "projects": [], "skills": [], "education": [],
                "certifications": [], "languages": [], "answers": [:]]
        raw[key] = value
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if typed == nil, let d = try? JSONSerialization.data(withJSONObject: raw) { typed = try? JSONDecoder().decode(CareerProfile.self, from: d) }
        guard let data = try? JSONSerialization.data(withJSONObject: raw, options: [.prettyPrinted, .sortedKeys]) else { return false }
        return (try? data.write(to: url, options: .atomic)) != nil
    }

    func resumeName(_ id: String?) -> String? { resumes.first { $0.id == id }?.name }

    var matches: [CareerJob] { jobs.filter { $0.status == "match" }.sorted { $0.score > $1.score } }
    var maybes: [CareerJob] { jobs.filter { $0.status == "maybe" }.sorted { $0.score > $1.score } }
    var tracked: [CareerJob] { jobs.filter { ["interested", "saved", "applied", "interview", "offer", "rejected"].contains($0.status) } }
}

// MARK: - The page

struct CareerPage: View {
    let model: Genesis
    let store: CareerStore
    let crew: EmployeeStore
    let nav: DashboardNav
    @AppStorage("careerTab") private var tab = Tab.matches
    @State private var showMaybes = false

    enum Tab: String, CaseIterable { case matches = "Matches", tracked = "Your jobs", companies = "Companies", about = "About you", profile = "Profile", search = "Search" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                PageHeader(title: "Career", subtitle: "Genesis looks for jobs for you every day, scores each one against your resume, and sends the best to your phone.")
                status
                // Companies and About you work without a resume; the job search and the profile need one.
                tabs
                switch tab {
                case .companies: CompaniesSection(model: model, store: store, crew: crew, nav: nav)
                case .about: AboutSection(model: model, store: store)
                case .profile: ProfileSection(model: model, store: store)
                case _ where store.profile == nil: ResumeDrop(model: model, store: store, first: true)
                case .matches: matches
                case .tracked: tracked
                case .search: SearchSettings(store: store)
                }
            }
            .padding(.horizontal, 34).padding(.top, 30).padding(.bottom, 30)
        }
        .scrollIndicators(.never)
        .onAppear { store.reload() }
        .onChange(of: model.careerRevision) { store.reload() }
        .onChange(of: model.employeeRevision) { store.reload() } // the crew adds companies as it works
    }

    private var status: some View {
        HStack(alignment: .center, spacing: 14) {
            if store.state.running == true {
                ProgressView().controlSize(.small)
                Text(store.state.step ?? "Looking for jobs…").font(.system(size: 14))
            } else {
                Image(systemName: store.prefs.enabled ? "checkmark.circle.fill" : "pause.circle.fill")
                    .foregroundStyle(store.prefs.enabled ? .green : Theme.muted)
                VStack(alignment: .leading, spacing: 2) {
                    Text(store.state.lastSummary ?? "Hasn't looked yet.").font(.system(size: 14, weight: .medium))
                    Text(store.prefs.enabled ? "Looks every day at \(store.prefs.time)\(lastRun)." : "Paused: turn it on under Search.")
                        .font(.system(size: 12)).foregroundStyle(Theme.muted)
                    if let errs = store.state.lastErrors, !errs.isEmpty {
                        Text("Couldn't reach: \(errs.joined(separator: "; "))").font(.system(size: 12)).foregroundStyle(.orange)
                    }
                }
            }
            Spacer()
            if !model.careerNote.isEmpty {
                Text(model.careerNote).font(.system(size: 12)).foregroundStyle(model.careerNoteError ? .orange : Theme.muted)
                    .multilineTextAlignment(.trailing).frame(maxWidth: 280, alignment: .trailing)
            }
            RoundButton(title: "Look now", icon: "magnifyingglass") { model.careerRun() }
                .disabled(store.state.running == true || store.profile == nil)
                .opacity(store.state.running == true || store.profile == nil ? 0.5 : 1)
        }
        .padding(18)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var lastRun: String {
        guard let s = store.state.lastRun, let d = ISO8601DateFormatter.withFraction.date(from: s) ?? ISO8601DateFormatter().date(from: s) else { return "" }
        return "; last looked \(d.formatted(.relative(presentation: .named)))"
    }

    private var tabs: some View {
        HStack(spacing: 6) {
            ForEach(Tab.allCases, id: \.self) { t in
                Button { tab = t } label: {
                    HStack(spacing: 6) {
                        Text(t.rawValue)
                        if let n = badge(t), n > 0 {
                            Text("\(n)").font(.system(size: 11, weight: .bold)).padding(.horizontal, 6).padding(.vertical, 1)
                                .background(tab == t ? Theme.bg.opacity(0.15) : Color.white.opacity(0.12), in: Capsule())
                        }
                    }
                    .font(.system(size: 14, weight: .medium))
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .background(tab == t ? Theme.text : Color.clear, in: Capsule())
                    .foregroundStyle(tab == t ? Theme.bg : Theme.muted)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(Theme.card, in: Capsule())
    }

    private func badge(_ t: Tab) -> Int? {
        switch t {
        case .matches: store.matches.count
        case .companies: store.companies.filter { $0.status == "new" }.count
        case .about: store.about.items.filter { !$0.confirmed }.count
        default: nil
        }
    }

    @ViewBuilder private var matches: some View {
        if store.matches.isEmpty {
            Empty(icon: "briefcase", text: store.state.lastRun == nil
                  ? "No matches yet. Press Look now, or wait for the daily search."
                  : "No new matches waiting. The next search is at \(store.prefs.time).")
        } else {
            LazyVStack(spacing: 12) {
                ForEach(store.matches) { JobCard(job: $0, model: model, store: store) }
            }
        }
        if !store.maybes.isEmpty {
            Button { showMaybes.toggle() } label: {
                Label(showMaybes ? "Hide near misses" : "Show \(store.maybes.count) near misses (lower scores, or you may not be eligible)",
                      systemImage: showMaybes ? "chevron.up" : "chevron.down")
                    .font(.system(size: 13)).foregroundStyle(Theme.muted)
            }
            .buttonStyle(.plain)
            if showMaybes {
                LazyVStack(spacing: 12) { ForEach(store.maybes) { JobCard(job: $0, model: model, store: store) } }
            }
        }
    }

    @ViewBuilder private var tracked: some View {
        if store.tracked.isEmpty {
            Empty(icon: "tray", text: "Jobs you mark Interested or Save show up here, so you can follow them through.")
        } else {
            LazyVStack(spacing: 12) { ForEach(store.tracked) { JobCard(job: $0, model: model, store: store) } }
        }
    }
}

extension ISO8601DateFormatter {
    static let withFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}

// MARK: - A job

private struct JobCard: View {
    let job: CareerJob
    let model: Genesis
    let store: CareerStore
    @State private var open = false
    @State private var skipping = false
    @State private var why = ""
    @State private var hover = false

    private static let stages: [(String, String)] = [("interested", "Interested"), ("saved", "Saved"), ("applied", "Applied"), ("interview", "Interviewing"), ("offer", "Offer"), ("rejected", "Didn't work out")]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 14) {
                Text("\(job.score)")
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                    .frame(width: 46, height: 46)
                    .background(scoreColor.opacity(0.18), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .foregroundStyle(scoreColor)
                VStack(alignment: .leading, spacing: 4) {
                    Text(job.title).font(.system(size: 16, weight: .semibold))
                    Text([job.company, job.location, job.type, job.salary].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · "))
                        .font(.system(size: 13)).foregroundStyle(Theme.muted)
                }
                Spacer()
                if job.status != "match" && job.status != "maybe" { stageMenu }
            }
            Text(job.pitch).font(.system(size: 14)).lineSpacing(2)
            if !job.eligible {
                Label("You may not be able to take this one from where you are.", systemImage: "exclamationmark.triangle").font(.system(size: 12)).foregroundStyle(.orange)
            }
            if open {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(job.reasons, id: \.self) { Label($0, systemImage: "checkmark").font(.system(size: 13)) }
                    ForEach(job.concerns, id: \.self) { Label($0, systemImage: "exclamationmark.circle").font(.system(size: 13)).foregroundStyle(.orange) }
                    if let f = job.feedback { Text("You said: “\(f)”").font(.system(size: 12)).foregroundStyle(Theme.muted) }
                }
            }
            if skipping {
                HStack(spacing: 10) {
                    TextField("Why not? (optional: it helps the next search)", text: $why)
                        .textFieldStyle(.plain).padding(8)
                        .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .onSubmit(skip)
                    RoundButton(title: "Skip", filled: false, action: skip)
                    Button("Cancel") { skipping = false }.buttonStyle(.plain).foregroundStyle(Theme.muted)
                }
                .font(.system(size: 13))
            }
            HStack(spacing: 10) {
                Button { NSWorkspace.shared.open(URL(string: job.url) ?? URL(string: "about:blank")!) } label: {
                    Label("Open on \(job.sourceName)", systemImage: "arrow.up.forward.square")
                }
                .buttonStyle(.plain).foregroundStyle(Theme.muted)
                Button(open ? "Less" : "Why") { open.toggle() }.buttonStyle(.plain).foregroundStyle(Theme.muted)
                if store.resumes.count > 1 { resumeMenu }
                Spacer()
                if job.status == "match" || job.status == "maybe" {
                    RoundButton(title: "Skip", filled: false, icon: "hand.thumbsdown") { skipping = true }
                    RoundButton(title: "Save", filled: false, icon: "bookmark") { model.careerJob(job.id, "s") }
                    RoundButton(title: "Interested", icon: "hand.thumbsup") { model.careerJob(job.id, "i") }
                }
            }
            .font(.system(size: 12))
        }
        .padding(18)
        .background(hover ? Theme.cardHover : Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onHover { hover = $0 }
    }

    private var stageMenu: some View {
        Menu {
            ForEach(Self.stages, id: \.0) { s in Button(s.1) { model.careerJob(job.id, s.0) } }
        } label: {
            Text(Self.stages.first { $0.0 == job.status }?.1 ?? job.status.capitalized).font(.system(size: 12, weight: .semibold))
        }
        .menuStyle(.borderlessButton).fixedSize()
    }

    /// Which resume version applications for this job use: the owner's pick, else the scoring's suggestion, else the default.
    private var resumeMenu: some View {
        let id = store.resumeName(job.resume) != nil ? job.resume : store.defaultResume
        let how = job.resumePicked == true ? "" : job.resume != nil && store.resumeName(job.resume) != nil ? " (suggested)" : " (default)"
        return Menu {
            ForEach(store.resumes) { r in
                Button { model.careerJobResume(job.id, resume: r.id) } label: {
                    if r.id == id { Label(r.name, systemImage: "checkmark") } else { Text(r.name) }
                }
            }
        } label: {
            Label("Resume: \(store.resumeName(id) ?? "?")\(how)", systemImage: "doc.text").font(.system(size: 12))
        }
        .menuStyle(.borderlessButton).fixedSize().foregroundStyle(Theme.muted)
        .help("Anything Genesis writes for this application uses only this version: jobs that aren't on it are never mentioned.")
    }

    private var scoreColor: Color { job.score >= 85 ? .green : job.score >= 70 ? Color(red: 0.36, green: 0.88, blue: 1) : .orange }

    private func skip() {
        model.careerJob(job.id, "x", feedback: why)
        skipping = false
    }
}

// MARK: - Resumes

/// Add resumes: drop them or choose them (several at once). While one is being read (about a minute), says so.
private struct ResumeDrop: View {
    let model: Genesis
    let store: CareerStore
    let first: Bool
    @State private var targeted = false

    var body: some View {
        VStack(spacing: 14) {
            if model.careerReading.isEmpty {
                Image(systemName: "doc.text.magnifyingglass").font(.system(size: 30)).foregroundStyle(Theme.muted)
                Text(first ? "Start with your resume" : "Add another resume").font(.system(size: 18, weight: .semibold))
                Text(first
                     ? "Drop it here, or choose it (PDF, Word, RTF or text). Genesis reads it into your profile, word for word, and builds the search from it. Keep several versions? Add them all: the search uses every one, and each application uses just one. They stay on this Mac."
                     : "Another version, e.g. one that leaves a job out. The search and scoring use all of them together; anything Genesis writes for an application uses only the one picked for that job.")
                    .font(.system(size: 13)).foregroundStyle(Theme.muted).multilineTextAlignment(.center).frame(maxWidth: 480)
                RoundButton(title: first ? "Choose resume…" : "Add resume…", icon: "folder", action: choose)
            } else {
                ProgressView().controlSize(.regular)
                Text(model.careerReading.count == 1 ? "Reading your resume…" : "Reading \(model.careerReading.count) resumes…").font(.system(size: 18, weight: .semibold))
                Text("\(model.careerReading.map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: ", ")). Genesis copies every role, word for word, so this takes about a minute each. You can leave this page.")
                    .font(.system(size: 13)).foregroundStyle(Theme.muted).multilineTextAlignment(.center).frame(maxWidth: 480)
            }
        }
        .padding(first ? 40 : 24)
        .frame(maxWidth: .infinity)
        .background(targeted ? Theme.cardHover : Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6, 6])).foregroundStyle(Theme.faint))
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    if let url { Task { @MainActor in model.careerImport(url) } }
                }
            }
            return !providers.isEmpty
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf, .rtf, .plainText, UTType(filenameExtension: "docx") ?? .data, UTType(filenameExtension: "doc") ?? .data, UTType(filenameExtension: "md") ?? .plainText]
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { for url in panel.urls { model.careerImport(url) } }
    }
}

/// The owner's resume versions: rename, make one the default, show the file, remove.
private struct ResumeList: View {
    let model: Genesis
    let store: CareerStore
    @State private var renaming: String?
    @State private var newName = ""
    @State private var removing: CareerResume?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(store.resumes.count == 1 ? "Your resume" : "Your resumes").font(.system(size: 18, weight: .semibold))
            Text(store.resumes.count == 1
                 ? "Keep different versions? Add them below: the search uses all of them, and each application uses just one."
                 : "The search and scoring use all \(store.resumes.count) together. Anything Genesis writes for an application uses only one: the one you pick on the job, else the one it suggests, else the default. Roles that aren't on that version are never mentioned.")
                .font(.system(size: 13)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            ForEach(store.resumes) { r in row(r) }
        }
        .padding(22).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .confirmationDialog("Remove “\(removing?.name ?? "")”?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Remove", role: .destructive) { if let r = removing { model.careerResume(r.id, "remove") }; removing = nil }
        } message: {
            Text(store.resumes.count == 1 ? "It's your only resume: the job search stops until you add one." : "Its copy on this Mac is deleted. The others stay.")
        }
    }

    private func row(_ r: CareerResume) -> some View {
        let isDefault = r.id == store.defaultResume
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: "doc.text").foregroundStyle(Theme.muted)
                if renaming == r.id {
                    TextField("Name", text: $newName).textFieldStyle(.plain).padding(7).frame(maxWidth: 280)
                        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .onSubmit { rename(r) }
                    RoundButton(title: "Save", filled: false) { rename(r) }
                    Button("Cancel") { renaming = nil }.buttonStyle(.plain).foregroundStyle(Theme.muted)
                } else {
                    Text(r.name).font(.system(size: 15, weight: .semibold))
                    if isDefault {
                        Text("Default").font(.system(size: 11, weight: .bold)).padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Color.white.opacity(0.12), in: Capsule())
                    }
                }
                Spacer()
                if renaming != r.id {
                    Menu {
                        Button("Rename") { newName = r.name; renaming = r.id }
                        if !isDefault { Button("Make default") { model.careerResume(r.id, "default") } }
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: r.file)]) }
                            .disabled(!FileManager.default.fileExists(atPath: r.file))
                        Divider()
                        Button("Remove…", role: .destructive) { removing = r }
                    } label: { Image(systemName: "ellipsis.circle").font(.system(size: 15)) }
                    .menuStyle(.borderlessButton).fixedSize().foregroundStyle(Theme.muted)
                }
            }
            Text("\(r.original) · \(r.facts.experience.count) roles, \(r.facts.skills.count) skills").font(.system(size: 12)).foregroundStyle(Theme.muted)
            if store.resumes.count > 1 {
                let missing = (store.profile?.experience ?? []).filter { !($0.on ?? []).contains(r.id) }
                if !missing.isEmpty {
                    Text("Leaves out: \(missing.map { "\($0.title), \($0.company)" }.joined(separator: "; "))")
                        .font(.system(size: 12)).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func rename(_ r: CareerResume) {
        let n = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !n.isEmpty && n != r.name { model.careerResume(r.id, "rename", name: n) }
        renaming = nil
    }
}

// MARK: - Profile

/// Everything Genesis knows about the owner's career, in one place: contact details, links, every role, project,
/// school and skill from the resumes, answers for forms, and the resumes themselves.
private struct ProfileSection: View {
    let model: Genesis
    let store: CareerStore
    @State private var answers: [String: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            BioCard(model: model, store: store)
            if store.profile == nil { ResumeDrop(model: model, store: store, first: true) }
            let p = store.profile ?? store.typed ?? .empty
            ContactCard(store: store, profile: p)
            LinksCard(store: store, profile: p)
            if let p = store.profile { RecordCard(store: store, profile: p) }
            ProfileCard {
                Text("Answers for application forms").font(.system(size: 18, weight: .semibold))
                Text("Forms ask these again and again. Answer once here; Genesis uses them when it weighs jobs and when it fills in applications.")
                    .font(.system(size: 13)).foregroundStyle(Theme.muted)
                ForEach(CareerStore.questions, id: \.key) { q in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(q.label).font(.system(size: 13, weight: .medium))
                        TextField("", text: Binding(get: { answers[q.key] ?? store.profile?.answers[q.key] ?? "" }, set: { answers[q.key] = $0 }))
                            .textFieldStyle(.plain).padding(9)
                            .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .onSubmit { store.saveAnswer(q.key, answers[q.key] ?? "") }
                    }
                }
                HStack { Spacer(); RoundButton(title: "Save answers", icon: "checkmark") { for (k, v) in answers { store.saveAnswer(k, v) }; answers = [:] } }
            }
            if !store.resumes.isEmpty { ResumeList(model: model, store: store) }
            if store.profile != nil { ResumeDrop(model: model, store: store, first: false) }
        }
    }
}

private struct ProfileCard<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content() }
            .padding(22).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

private func profileField(_ text: Binding<String>, _ prompt: String) -> some View {
    TextField(prompt, text: text).textFieldStyle(.plain).padding(9)
        .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
}

/// Name and headline from the resume; email, phone and where they live, from the resume unless typed here.
private struct ContactCard: View {
    let store: CareerStore
    let profile: CareerProfile
    @State private var email = ""
    @State private var phone = ""
    @State private var location = ""

    private var saved: CareerProfile.Contact { profile.contact ?? CareerProfile.Contact() }
    private var dirty: Bool { email != (saved.email ?? "") || phone != (saved.phone ?? "") || location != (saved.location ?? "") }

    var body: some View {
        ProfileCard {
            Text(profile.name.isEmpty ? "Your profile" : profile.name).font(.system(size: 22, weight: .semibold))
            if !profile.headline.isEmpty { Text(profile.headline).foregroundStyle(Theme.muted) }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                row("Email", $email, profile.email ?? "you@example.com")
                row("Phone", $phone, profile.phone ?? "+234…")
                row("Lives in", $location, profile.location ?? "City, country")
            }
            .padding(.top, 6)
            HStack {
                Text("Applications use these. Leave one empty to use what your resume says (shown in grey).")
                    .font(.system(size: 12)).foregroundStyle(Theme.faint)
                Spacer()
                if dirty { RoundButton(title: "Save", icon: "checkmark") { store.saveContact(.init(email: email, phone: phone, location: location)) } }
            }
        }
        .onAppear(perform: load)
        .onChange(of: profile.contact) { load() }
    }

    private func row(_ label: String, _ text: Binding<String>, _ prompt: String) -> some View {
        GridRow {
            Text(label).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.muted).gridColumnAlignment(.trailing)
            profileField(text, prompt).onSubmit { if dirty { store.saveContact(.init(email: email, phone: phone, location: location)) } }
        }
    }

    private func load() { email = saved.email ?? ""; phone = saved.phone ?? ""; location = saved.location ?? "" }
}

/// LinkedIn, X, GitHub and a portfolio always offered; any others added. Filled from the resume until changed here.
private struct LinksCard: View {
    let store: CareerStore
    let profile: CareerProfile

    struct Row: Identifiable, Equatable { var id = UUID(); var label: String; var url: String; var preset: Bool }

    static let presets: [(kind: String, prompt: String)] = [
        ("LinkedIn", "linkedin.com/in/you"), ("X", "x.com/you"), ("GitHub", "github.com/you"), ("Portfolio", "yoursite.com"),
    ]

    @State private var rows: [Row] = []
    @State private var start: [Row] = []
    @State private var removed: [Row] = []

    var body: some View {
        ProfileCard {
            Text("Your links").font(.system(size: 18, weight: .semibold))
            Text("When a form asks for your LinkedIn, X, GitHub or portfolio, Genesis fills it in from here. A link that isn't here is left empty, never made up.")
                .font(.system(size: 13)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 8) {
                ForEach($rows) { $r in line($r) }
            }
            .padding(.top, 4)
            HStack {
                Button { rows.append(Row(label: "", url: "", preset: false)) } label: { Label("Add a link", systemImage: "plus") }
                    .buttonStyle(.plain).foregroundStyle(Theme.muted).font(.system(size: 13, weight: .medium))
                Spacer()
                if rows != start || !removed.isEmpty { RoundButton(title: "Save links", icon: "checkmark", action: save) }
            }
        }
        .onAppear(perform: load)
        .onChange(of: profile.myLinks) { load() }
        .onChange(of: profile.links) { load() }
    }

    private func line(_ r: Binding<Row>) -> some View {
        let kind = CareerProfile.kind(.init(label: r.wrappedValue.label, url: r.wrappedValue.url))
        let fromResume = !r.wrappedValue.url.isEmpty && !(profile.myLinks ?? []).contains { CareerProfile.kind($0).lowercased() == kind.lowercased() }
            && (profile.links ?? []).contains { CareerProfile.same($0.url, r.wrappedValue.url) }
        return HStack(spacing: 10) {
            if r.wrappedValue.preset {
                Text(r.wrappedValue.label).font(.system(size: 13, weight: .medium)).frame(width: 84, alignment: .leading)
            } else {
                profileField(r.label, "Name").frame(width: 84)
            }
            profileField(r.url, Self.presets.first { $0.kind == r.wrappedValue.label }?.prompt ?? "Link").onSubmit(save)
            if fromResume { Text("From resume").font(.system(size: 11)).foregroundStyle(Theme.faint).fixedSize() }
            Button { open(r.wrappedValue.url) } label: { Image(systemName: "arrow.up.right.square") }
                .buttonStyle(.plain).foregroundStyle(Theme.muted).disabled(r.wrappedValue.url.trimmingCharacters(in: .whitespaces).isEmpty)
                .help("Open it")
            if !r.wrappedValue.preset {
                Button { removed.append(r.wrappedValue); rows.removeAll { $0.id == r.wrappedValue.id } } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).foregroundStyle(Theme.muted).help("Remove")
            } else {
                Color.clear.frame(width: 12, height: 1)
            }
        }
    }

    private func open(_ s: String) {
        let t = s.trimmingCharacters(in: .whitespaces)
        if let url = URL(string: t.contains("://") ? t : "https://\(t)") { NSWorkspace.shared.open(url) }
    }

    private func load() {
        let mine = profile.myLinks ?? [], resume = profile.links ?? []
        func url(_ kind: String) -> String {
            if let m = mine.first(where: { CareerProfile.kind($0) == kind }) { return m.url }
            return resume.first { CareerProfile.kind($0) == kind }?.url ?? ""
        }
        let presets = Self.presets.map { Row(label: $0.kind, url: url($0.kind), preset: true) }
        // Every other link in use, a second of a kind too (a resume with a portfolio and a website).
        rows = presets + profile.allLinks.filter { l in !presets.contains { CareerProfile.same($0.url, l.url) } }.map { Row(label: $0.label, url: $0.url, preset: false) }
        start = rows
        removed = []
    }

    /// The owner's links as the engine keeps them: each one set; an emptied one blanks the resume's of that kind.
    private func save() {
        let resumeKinds = Set((profile.links ?? []).map { CareerProfile.kind($0).lowercased() })
        var out: [CareerProfile.Link] = [], blanks: [CareerProfile.Link] = []
        for r in rows + removed.map({ Row(label: $0.label, url: "", preset: false) }) {
            let label = r.label.trimmingCharacters(in: .whitespaces), url = r.url.trimmingCharacters(in: .whitespaces)
            if label.isEmpty && url.isEmpty { continue }
            let link = CareerProfile.Link(label: label.isEmpty ? CareerProfile.kind(.init(label: "", url: url)) : label, url: url)
            if url.isEmpty { blanks.append(link) } else if !out.contains(where: { CareerProfile.same($0.url, url) }) { out.append(link) }
        }
        // An emptied link stops the resume's of its kind being used, unless another of that kind is set here.
        let kinds = Set(out.map { CareerProfile.kind($0).lowercased() })
        for b in blanks + (profile.myLinks ?? []).filter({ $0.url.isEmpty }) {
            let k = CareerProfile.kind(b).lowercased()
            if resumeKinds.contains(k) && !kinds.contains(k) && !out.contains(where: { $0.url.isEmpty && CareerProfile.kind($0).lowercased() == k }) { out.append(.init(label: b.label, url: "")) }
        }
        store.saveLinks(out)
        load()
    }
}

/// Everything from the resumes: summary, every role (with its points), projects, schools, skills, certificates, languages.
private struct RecordCard: View {
    let store: CareerStore
    let profile: CareerProfile
    @State private var open: Set<String> = []

    var body: some View {
        ProfileCard {
            Text("Your career").font(.system(size: 18, weight: .semibold))
            if !profile.summary.isEmpty { Text(profile.summary).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true) }
            heading("Experience", profile.experience.count)
            ForEach(profile.experience, id: \.self) { e in role(e) }
            if let projects = profile.projects, !projects.isEmpty {
                heading("Projects", projects.count)
                ForEach(projects, id: \.self) { x in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(x.name).font(.system(size: 14, weight: .medium))
                            if let u = x.url, !u.isEmpty, let url = URL(string: u.contains("://") ? u : "https://\(u)") {
                                Link(destination: url) { Image(systemName: "arrow.up.right.square") }.foregroundStyle(Theme.muted)
                            }
                        }
                        if !x.description.isEmpty { Text(x.description).font(.system(size: 12)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true) }
                    }
                }
            }
            if let schools = profile.education, !schools.isEmpty {
                heading("Education", schools.count)
                ForEach(schools, id: \.self) { e in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(e.qualification.isEmpty ? e.school : e.qualification).font(.system(size: 14, weight: .medium))
                        Text([e.qualification.isEmpty ? nil : e.school, e.dates].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.system(size: 12)).foregroundStyle(Theme.muted)
                    }
                }
            }
            if !profile.skills.isEmpty { heading("Skills", profile.skills.count); Chips(words: profile.skills) }
            if let c = profile.certifications, !c.isEmpty { heading("Certifications", c.count); Chips(words: c) }
            if let l = profile.languages, !l.isEmpty { heading("Languages", l.count); Chips(words: l) }
            Text(store.resumes.count > 1
                 ? "Every role from all \(store.resumes.count) resumes, for the search and the scoring. Everything Genesis writes for you is built only from these facts, one version at a time. To change them, change the resume and add it again."
                 : "Read from \(store.resumes.first?.original ?? URL(fileURLWithPath: profile.source ?? "").lastPathComponent), word for word. Everything Genesis writes for you is built only from these facts. To change them, change the resume and add it again.")
                .font(.system(size: 12)).foregroundStyle(Theme.faint).padding(.top, 8).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func heading(_ title: String, _ count: Int) -> some View {
        Text(count > 1 ? "\(title) · \(count)" : title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted)
            .textCase(.uppercase).padding(.top, 10)
    }

    private func role(_ e: CareerProfile.Experience) -> some View {
        let key = "\(e.company)|\(e.title)"
        let isOpen = open.contains(key)
        return VStack(alignment: .leading, spacing: 4) {
            Button {
                if isOpen { open.remove(key) } else { open.insert(key) }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(e.title), \(e.company)").font(.system(size: 14, weight: .medium))
                        Text(([[e.start, e.end].compactMap { $0 }.joined(separator: " – "), e.location ?? ""].filter { !$0.isEmpty }.joined(separator: " · ") + onlyOn(e)))
                            .font(.system(size: 12)).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    if !e.bullets.isEmpty {
                        Image(systemName: isOpen ? "chevron.up" : "chevron.down").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.faint)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(e.bullets.isEmpty)
            if isOpen {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(e.bullets, id: \.self) { b in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("•").foregroundStyle(Theme.faint)
                            Text(b).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.leading, 4).textSelection(.enabled)
            }
        }
        .padding(.top, 4)
    }

    /// With several versions: the ones a role is on, when it isn't on all of them.
    private func onlyOn(_ e: CareerProfile.Experience) -> String {
        guard store.resumes.count > 1, let on = e.on, on.count < store.resumes.count else { return "" }
        return "  ·  Only on: \(on.compactMap { store.resumeName($0) }.joined(separator: ", "))"
    }
}

// MARK: - What to look for

private struct SearchSettings: View {
    @Bindable var store: CareerStore

    private static let types: [(String, String, String)] = [
        ("remote", "Remote, worldwide", "Remote roles open to where you live"),
        ("relocation", "Relocation / visa", "Roles abroad that sponsor a visa or relocation"),
        ("local", "Local", "On-site or hybrid near where you live"),
        ("contract", "Contract and freelance", "Alongside full-time roles"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            card("Job search", note: store.prefs.enabled ? "Genesis looks once a day at the time below, while your Mac is awake and online." : "Paused. Nothing is searched until you turn it back on.") {
                Toggle("Look for jobs every day", isOn: bind(\.enabled)).toggleStyle(.switch)
                HStack {
                    Text("At")
                    TextField("07:30", text: bind(\.time)).textFieldStyle(.plain).frame(width: 60).padding(6)
                        .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    Spacer()
                }
                Toggle("Send the best matches to Telegram", isOn: bind(\.digest)).toggleStyle(.switch)
                Stepper("Up to \(store.prefs.digestSize) jobs a day", value: bind(\.digestSize), in: 1...15)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Show jobs scoring \(store.prefs.matchScore) or more").font(.system(size: 13))
                    Slider(value: Binding(get: { Double(store.prefs.matchScore) }, set: { store.prefs.matchScore = Int($0); store.savePrefs() }), in: 50...95, step: 5)
                }
            }
            card("Roles", note: "Job titles to look for. Read from your resume; add or remove any.") {
                ChipEditor(words: bind(\.roles), placeholder: "Add a job title")
            }
            card("Skills and keywords", note: "Words that make a job relevant to you.") {
                ChipEditor(words: bind(\.keywords), placeholder: "Add a skill or keyword")
            }
            card("Kinds of work", note: "Where and how you're willing to work.") {
                ForEach(Self.types, id: \.0) { t in
                    Toggle(isOn: Binding(
                        get: { store.prefs.workTypes.contains(t.0) },
                        set: { on in
                            store.prefs.workTypes.removeAll { $0 == t.0 }
                            if on { store.prefs.workTypes.append(t.0) }
                            store.savePrefs()
                        })) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(t.1).font(.system(size: 14))
                            Text(t.2).font(.system(size: 12)).foregroundStyle(Theme.muted)
                        }
                    }
                    .toggleStyle(.switch)
                }
            }
            card("More about what you want", note: "Genesis weighs these when it scores a job. It also learns from the jobs you mark Interested or Skip.") {
                field("Level", "e.g. senior / lead", bind(\.seniority))
                field("Lowest pay worth it", "e.g. $60k a year, or ₦1.5m a month", bind(\.minPay))
                field("Anything else", "e.g. product companies over agencies; no crypto", bind(\.notes))
                Text("Rule out jobs that mention").font(.system(size: 13, weight: .medium)).padding(.top, 4)
                ChipEditor(words: bind(\.avoid), placeholder: "e.g. unpaid, sales, internship")
            }
            card("Companies you follow", note: "Their own job boards are checked every day. Write the board and the company's name in its job-board address: greenhouse:vercel, ashby:linear, lever:company.") {
                ChipEditor(words: bind(\.companies), placeholder: "greenhouse:company")
            }
            Text("Jobs come from Remotive, Remote OK, Himalayas, Jobicy, We Work Remotely, Arbeitnow, the companies you follow, and a web search for jobs where you live and roles abroad with sponsorship.")
                .font(.system(size: 12)).foregroundStyle(Theme.faint)
        }
    }

    private func bind<T>(_ key: WritableKeyPath<CareerPreferences, T>) -> Binding<T> {
        Binding(get: { store.prefs[keyPath: key] }, set: { store.prefs[keyPath: key] = $0; store.savePrefs() })
    }

    private func field(_ label: String, _ prompt: String, _ text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 13, weight: .medium))
            TextField(prompt, text: text).textFieldStyle(.plain).padding(9)
                .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
    }

    private func card<Content: View>(_ title: String, note: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.system(size: 18, weight: .semibold))
            Text(note).font(.system(size: 13)).foregroundStyle(Theme.muted)
            content()
        }
        .padding(22).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

/// Words as chips with an ✕, and a field to add more (commas add several).
struct ChipEditor: View {
    @Binding var words: [String]
    let placeholder: String
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !words.isEmpty {
                FlowLayout(spacing: 8) {
                    ForEach(words, id: \.self) { w in
                        HStack(spacing: 6) {
                            Text(w).font(.system(size: 13, weight: .medium))
                            Button { words.removeAll { $0 == w } } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                                .buttonStyle(.plain).foregroundStyle(Theme.muted).accessibilityLabel("Remove \(w)")
                        }
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(.white.opacity(0.09), in: Capsule())
                    }
                }
            }
            TextField(placeholder, text: $draft).textFieldStyle(.plain).padding(9)
                .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .onSubmit {
                    let known = Set(words.map { $0.lowercased() })
                    let new = draft.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !known.contains($0.lowercased()) }
                    if !new.isEmpty { words += new }
                    draft = ""
                }
        }
    }
}

struct Chips: View {
    let words: [String]
    var body: some View {
        FlowLayout(spacing: 6) {
            ForEach(words, id: \.self) { Text($0).font(.system(size: 12)).padding(.horizontal, 10).padding(.vertical, 4).background(.white.opacity(0.06), in: Capsule()) }
        }
    }
}
