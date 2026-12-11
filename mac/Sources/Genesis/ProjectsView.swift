import SwiftUI

// MARK: - Data (the engine's src/projects.ts writes data/projects/<id>.json)

struct ProjectHandoff: Codable, Hashable {
    var done: String
    var next: String
    var decisions: String
    var question: String?
}

struct ProjectHire: Codable, Hashable {
    var name: String
    var role: String
    var instructions: String
    var capabilities: [String]
}

struct ProjectStep: Codable, Hashable, Identifiable {
    var id: String
    var memberId: String
    var memberName: String
    var hire: ProjectHire?
    var task: String
    var deliverable: String
    var status: String
    var runIds: [String]
    var handoff: ProjectHandoff?
    var answers: [Answer]?
    var summary: String?
    var changes: [String]?
    var files: [String]?
    struct Answer: Codable, Hashable { var question: String; var answer: String }
}

struct Project: Codable, Hashable, Identifiable {
    var id: String
    var title: String
    var goal: String
    var status: String
    var note: String?
    var folder: String?
    var created: String
    var approvedAt: String?
    var endedAt: String?
    var steps: [ProjectStep]
    var error: String?
    var reviewHandoffs: Bool?

    var doneCount: Int { steps.filter { $0.status == "done" }.count }
    var statusWords: String {
        switch status {
        case "planning": "Planning…"
        case "draft": "Plan ready for you"
        case "running": "Working"
        case "waiting": "Waiting for you"
        case "done": "Done"
        case "stopped": "Stopped"
        default: "Didn't finish"
        }
    }
    var statusColor: Color {
        switch status {
        case "draft", "waiting": .yellow
        case "running", "planning": .blue
        case "done": .green
        case "failed": .orange
        default: Theme.muted
        }
    }
}

@MainActor @Observable
final class ProjectStore {
    private(set) var projects: [Project] = []
    private let dir: URL

    init(dataDir: URL) {
        dir = dataDir.appendingPathComponent("projects")
        reload()
    }

    func reload() {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        let found = files.filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(Project.self, from: Data(contentsOf: $0)) }
            .sorted { $0.created > $1.created }
        if found != projects { projects = found }
    }

    /// Plans and questions waiting for the owner (the sidebar badge).
    var waitingForYou: Int { projects.filter { $0.status == "draft" || $0.status == "waiting" }.count }
}

// MARK: - The page

struct ProjectsPage: View {
    let model: Genesis
    let store: ProjectStore
    let crew: EmployeeStore
    @Bindable var nav: DashboardNav
    @State private var goal = ""

    var body: some View {
        Group {
            if let id = nav.project, let project = store.projects.first(where: { $0.id == id }) {
                ProjectBoard(model: model, project: project, crew: crew) { nav.project = nil }
                    .id(project.id)
            } else {
                list
            }
        }
        .onAppear { store.reload(); crew.reload() }
        .onChange(of: model.projectRevision) { store.reload() }
        .onChange(of: model.employeeRevision) { crew.reload() }
        .onChange(of: model.projectNote) {
            // A plan just came back: open it.
            if nav.planning, let id = model.projectNoteFor, store.projects.contains(where: { $0.id == id }) { nav.project = id }
            nav.planning = false
        }
    }

    private var list: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                PageHeader(title: "Projects", subtitle: "Give the crew a goal. Genesis plans who does what; nothing starts until you approve it.")

                VStack(alignment: .leading, spacing: 12) {
                    Text("New project").font(.system(size: 18, weight: .semibold))
                    TextEditor(text: $goal)
                        .font(.system(size: 14.5)).scrollContentBackground(.hidden)
                        .frame(minHeight: 70).padding(10)
                        .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(alignment: .topLeading) {
                            if goal.isEmpty {
                                Text("The goal, e.g. “Make a tiny fitness app: a logo, a one-screen UI and a backend skeleton”")
                                    .font(.system(size: 14.5)).foregroundStyle(Theme.faint).padding(15).allowsHitTesting(false)
                            }
                        }
                        .accessibilityLabel("Project goal")
                    HStack(spacing: 12) {
                        RoundButton(title: nav.planning ? "Planning…" : "Plan it", icon: "sparkles") {
                            guard !nav.planning, goal.trimmingCharacters(in: .whitespacesAndNewlines).count >= 5 else { return }
                            nav.planning = true
                            model.planProject(goal)
                            goal = ""
                        }
                        if nav.planning { ProgressView().controlSize(.small) }
                        Text(nav.planning ? "Genesis is planning it: about half a minute." : "You can also just ask Genesis: “Start a project to…”")
                            .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                    }
                }
                .padding(22)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))

                if store.projects.isEmpty {
                    Empty(icon: "rectangle.3.group", text: "No projects yet.")
                } else {
                    ForEach(store.projects) { p in
                        Button { nav.project = p.id } label: { ProjectRow(project: p) }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Project \(p.title)")
                    }
                }
            }
            .padding(.horizontal, 34)
            .padding(.vertical, 30)
        }
        .scrollIndicators(.never)
    }
}

private struct ProjectRow: View {
    let project: Project
    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: "rectangle.3.group").font(.system(size: 18)).frame(width: 40, height: 40)
                .background(.white.opacity(0.06), in: Circle())
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 10) {
                    Text(project.title).font(.system(size: 16, weight: .semibold))
                    StatusChip(text: project.statusWords, color: project.statusColor)
                }
                Text(project.goal).font(.system(size: 13)).foregroundStyle(Theme.muted).lineLimit(2)
                if !project.steps.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(project.steps) { s in
                            Capsule().fill(StepRow.color(s.status)).frame(width: 22, height: 5)
                        }
                        Text("\(project.doneCount) of \(project.steps.count) done").font(.system(size: 12)).foregroundStyle(Theme.faint)
                    }
                }
            }
            Spacer()
            Image(systemName: "chevron.right").foregroundStyle(Theme.faint)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .contentShape(Rectangle())
    }
}

struct StatusChip: View {
    let text: String
    let color: Color
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text).font(.system(size: 11.5, weight: .semibold))
        }
        .padding(.horizontal, 9).padding(.vertical, 3)
        .background(.white.opacity(0.07), in: Capsule())
    }
}

// MARK: - One project: the plan to approve, then the board

private struct EditableStep: Identifiable, Hashable {
    var id: String
    /// An existing member's id, or "hire:<name>" for one the plan would add.
    var member: String
    var task: String
    var deliverable: String
}

private struct ProjectBoard: View {
    let model: Genesis
    let project: Project
    let crew: EmployeeStore
    let back: () -> Void
    @State private var steps: [EditableStep] = []
    @State private var title = ""
    @State private var answers: [String: String] = [:]
    @State private var note = ""
    @State private var reviewHandoffs = true
    @State private var changes: [String: String] = [:]

    /// Members the plan would add, by name.
    private var hires: [ProjectHire] {
        var seen = Set<String>()
        return project.steps.compactMap(\.hire).filter { seen.insert($0.name.lowercased()).inserted }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Button(action: back) {
                    Label("Projects", systemImage: "chevron.left").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.muted)
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 12) {
                        Text(project.title).font(.system(size: 34, weight: .semibold)).tracking(-0.6)
                        StatusChip(text: project.statusWords, color: project.statusColor)
                    }
                    Text(project.goal).font(.system(size: 14.5)).foregroundStyle(Theme.muted)
                    if let folder = project.folder {
                        HStack(spacing: 8) {
                            Image(systemName: "folder").foregroundStyle(Theme.muted)
                            Text(folder.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                .font(.system(size: 12.5, design: .monospaced)).foregroundStyle(Theme.muted)
                            Button("Show in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: folder)) }
                                .buttonStyle(.plain).font(.system(size: 12.5, weight: .semibold))
                        }
                    }
                }

                switch project.status {
                case "planning":
                    HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Genesis is planning it…").foregroundStyle(Theme.muted) }
                case "draft":
                    planEditor
                default:
                    if let error = project.error { Text(error).foregroundStyle(.orange) }
                    board
                }
                if !note.isEmpty { Text(note).font(.system(size: 12.5)).foregroundStyle(Theme.muted) }
            }
            .padding(.horizontal, 34)
            .padding(.vertical, 30)
        }
        .scrollIndicators(.never)
        .onAppear(perform: loadDraft)
        .onChange(of: model.projectNote) { if model.projectNoteFor == project.id { note = model.projectNote } }
    }

    // MARK: The plan: approve or edit before anything runs

    private func loadDraft() {
        title = project.title
        reviewHandoffs = project.reviewHandoffs ?? true
        steps = project.steps.map {
            EditableStep(id: $0.id, member: $0.memberId.isEmpty ? "hire:\($0.hire?.name ?? $0.memberName)" : $0.memberId,
                         task: $0.task, deliverable: $0.deliverable)
        }
    }

    private var planEditor: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let n = project.note { Text(n).font(.system(size: 13.5)).foregroundStyle(Theme.muted) }
            if !hires.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("New to the crew if you approve").font(.system(size: 13, weight: .semibold))
                    ForEach(hires, id: \.name) { h in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "person.badge.plus").foregroundStyle(Theme.muted)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(h.name).font(.system(size: 13.5, weight: .medium))
                                Text("\(h.role) Can: \(h.capabilities.compactMap { c in EmployeeStore.capabilities.first { $0.id == c }?.label.lowercased() }.joined(separator: ", ").ifEmpty("work in the project folder")).")
                                    .font(.system(size: 12)).foregroundStyle(Theme.muted)
                            }
                        }
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }

            HStack(spacing: 10) {
                Text("Folder name").foregroundStyle(Theme.muted).frame(width: 92, alignment: .leading)
                TextField("Project name", text: $title).textFieldStyle(.plain).padding(9)
                    .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            ForEach(Array(steps.enumerated()), id: \.element.id) { i, step in
                stepEditor(i, step)
            }
            Button {
                steps.append(EditableStep(id: "new-\(UUID().uuidString.prefix(6))", member: steps.last?.member ?? "", task: "", deliverable: ""))
            } label: { Label("Add a step", systemImage: "plus") }
                .buttonStyle(.plain).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted)

            Toggle(isOn: $reviewHandoffs) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Check each hand-off before the next member starts").font(.system(size: 14, weight: .medium))
                    Text("You see what was made, then Continue, Change something or Stop. Off: the crew runs straight through.")
                        .font(.system(size: 12)).foregroundStyle(Theme.muted)
                }
            }
            .toggleStyle(.switch)

            HStack(spacing: 10) {
                RoundButton(title: "Approve and start", icon: "checkmark") { approve() }
                RoundButton(title: "Cancel plan", filled: false) { model.projectAction("projectCancel", id: project.id) }
                Text("Starting makes the folder, adds any new crew members, and the first one begins.")
                    .font(.system(size: 12)).foregroundStyle(Theme.faint)
            }
        }
    }

    private func stepEditor(_ i: Int, _ step: EditableStep) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("\(i + 1)").font(.system(size: 13, weight: .bold)).frame(width: 26, height: 26)
                    .background(.white.opacity(0.1), in: Circle())
                Picker("Crew member", selection: $steps[i].member) {
                    ForEach(crew.employees) { e in Text(e.name).tag(e.id) }
                    ForEach(hires, id: \.name) { h in Text("\(h.name) (new)").tag("hire:\(h.name)") }
                }
                .labelsHidden().frame(width: 240)
                Spacer()
                Button { move(i, by: -1) } label: { Image(systemName: "arrow.up") }.disabled(i == 0)
                    .accessibilityLabel("Move step \(i + 1) up")
                Button { move(i, by: 1) } label: { Image(systemName: "arrow.down") }.disabled(i == steps.count - 1)
                    .accessibilityLabel("Move step \(i + 1) down")
                Button { steps.remove(at: i) } label: { Image(systemName: "trash") }.disabled(steps.count == 1)
                    .accessibilityLabel("Remove step \(i + 1)")
            }
            .buttonStyle(.plain).foregroundStyle(Theme.muted)
            TextEditor(text: $steps[i].task)
                .font(.system(size: 13.5)).scrollContentBackground(.hidden).frame(minHeight: 54).padding(8)
                .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityLabel("Task for step \(i + 1)")
            HStack(spacing: 8) {
                Text("Delivers").font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                TextField("What it leaves in the folder", text: $steps[i].deliverable).textFieldStyle(.plain).padding(8)
                    .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityLabel("Deliverable for step \(i + 1)")
            }
            if i < steps.count - 1 {
                Label("hands off to step \(i + 2)", systemImage: "arrow.turn.down.right").font(.system(size: 11.5)).foregroundStyle(Theme.faint)
            }
        }
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func move(_ i: Int, by d: Int) {
        let j = i + d
        guard steps.indices.contains(j) else { return }
        steps.swapAt(i, j)
    }

    private func approve() {
        let byName = Dictionary(hires.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [[String: Any]] = []
        for s in steps {
            guard !s.task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { note = "Each step needs a task."; return }
            var d: [String: Any] = ["task": s.task, "deliverable": s.deliverable]
            if !s.id.hasPrefix("new-") { d["id"] = s.id }
            if s.member.hasPrefix("hire:"), let h = byName[String(s.member.dropFirst(5))] {
                d["hire"] = ["name": h.name, "role": h.role, "instructions": h.instructions, "capabilities": h.capabilities]
            } else if !s.member.isEmpty {
                d["memberId"] = s.member
            } else { note = "Each step needs a crew member."; return }
            out.append(d)
        }
        model.approveProject(project.id, title: title, steps: out, reviewHandoffs: reviewHandoffs)
    }

    // MARK: The board: the hand-offs in order

    private var board: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(project.steps.enumerated()), id: \.element.id) { i, s in
                HStack(alignment: .top, spacing: 14) {
                    // The line through the hand-offs, with each step's dot.
                    VStack(spacing: 0) {
                        Circle().fill(StepRow.color(s.status)).frame(width: 12, height: 12).padding(.top, 20)
                        if i < project.steps.count - 1 {
                            Rectangle().fill(.white.opacity(0.1)).frame(width: 2).frame(maxHeight: .infinity)
                        }
                    }
                    .frame(width: 12)
                    StepRow(number: i + 1, step: s, project: project, isLast: i == project.steps.count - 1,
                            answer: Binding(get: { answers[s.id] ?? "" }, set: { answers[s.id] = $0 }),
                            change: Binding(get: { changes[s.id] ?? "" }, set: { changes[s.id] = $0 }),
                            act: { kind, text in model.projectAction(kind, id: project.id, step: s.id, answer: kind == "projectAnswer" ? text : nil,
                                                                     change: kind == "projectChange" ? text : nil) })
                        .padding(.bottom, 14)
                }
            }
            HStack(spacing: 12) {
                if project.status == "running" || project.status == "waiting" {
                    RoundButton(title: "Stop project", filled: false) { model.projectAction("projectStop", id: project.id) }
                }
                Text(project.reviewHandoffs == false ? "Runs straight through (no hand-off checks)." : "You check each hand-off before the next member starts.")
                    .font(.system(size: 12)).foregroundStyle(Theme.faint)
            }
            .padding(.bottom, 18)
            if let folder = project.folder { FolderFiles(folder: folder, revision: model.projectRevision) }
        }
    }
}

/// One step on the timeline: who, what, its status; its hand-off with previews of what it made; and what you can do.
private struct StepRow: View {
    let number: Int
    let step: ProjectStep
    let project: Project
    let isLast: Bool
    @Binding var answer: String
    @Binding var change: String
    let act: (String, String?) -> Void
    @State private var changing = false

    static func color(_ status: String) -> Color {
        switch status {
        case "done": .green
        case "working", "queued": .blue
        case "waiting", "question", "review": .yellow
        case "failed": .orange
        default: Color.white.opacity(0.18)
        }
    }

    private var words: String {
        switch step.status {
        case "todo": "To do"
        case "queued": "Up next"
        case "working": "Working…"
        case "waiting": "Waiting for your yes (Crew page)"
        case "question": "Has a question for you"
        case "review": "Handed off: check it, then continue"
        case "done": "Done"
        case "failed": "Didn't finish"
        default: "Skipped"
        }
    }

    /// The last step, once the project is done, can still be changed.
    private var canChange: Bool { step.status == "review" || (isLast && step.status == "done" && project.status == "done") }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                if step.status == "working" || step.status == "queued" || step.status == "review" || step.status == "question" {
                    CrewDots(mood: step.status == "working" || step.status == "queued" ? .working : .waiting, size: 30, seed: step.memberId)
                }
                Text("\(number). \(step.memberName)").font(.system(size: 15, weight: .semibold))
                Text(words).font(.system(size: 12, weight: .medium))
                    .foregroundStyle(step.status == "review" || step.status == "question" ? .yellow : Theme.muted)
                Spacer()
            }
            Text(step.task).font(.system(size: 13)).foregroundStyle(Theme.muted).lineLimit(step.status == "todo" ? 2 : 3)
            Label(step.deliverable, systemImage: "shippingbox").font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(2)

            if let h = step.handoff, ["done", "review", "waiting"].contains(step.status) {
                VStack(alignment: .leading, spacing: 5) {
                    if !h.done.isEmpty { line("Done", h.done) }
                    if !h.next.isEmpty, !isLast { line("Next", h.next) }
                    if !h.decisions.isEmpty { line("Decisions", h.decisions) }
                    ForEach(step.changes ?? [], id: \.self) { c in line("You asked for", c) }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            // What it made, with previews (shown while it waits for your OK, and on the last step).
            if let folder = project.folder, let files = step.files, !files.isEmpty, step.status == "review" || (isLast && step.status == "done") {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(files.prefix(8), id: \.self) { f in FilePreview(folder: folder, path: f) }
                    }
                }
                .scrollIndicators(.never)
            }

            if step.status == "question", let q = step.handoff?.question {
                Text(q).font(.system(size: 14, weight: .medium))
                HStack(spacing: 8) {
                    TextField("Your answer", text: $answer).textFieldStyle(.plain).padding(9)
                        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .onSubmit { send("projectAnswer", $answer) }
                    RoundButton(title: "Send answer") { send("projectAnswer", $answer) }
                }
            }
            if canChange {
                if changing {
                    HStack(spacing: 8) {
                        TextField("What should \(step.memberName) change?", text: $change).textFieldStyle(.plain).padding(9)
                            .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .onSubmit { send("projectChange", $change) }
                            .accessibilityLabel("Change request")
                        RoundButton(title: "Send") { send("projectChange", $change) }
                        RoundButton(title: "Cancel", filled: false) { changing = false }
                    }
                } else {
                    HStack(spacing: 8) {
                        if step.status == "review" {
                            RoundButton(title: "Continue", icon: "arrow.right") { act("projectContinue", nil) }
                        }
                        RoundButton(title: "Change something", filled: false) { changing = true }
                        if step.status == "review" {
                            RoundButton(title: "Stop", filled: false) { act("projectStop", nil) }
                        }
                    }
                }
            }
            if step.status == "failed" {
                if let s = step.summary { Text(s).font(.system(size: 12.5)).foregroundStyle(.orange).lineLimit(3) }
                HStack(spacing: 8) {
                    RoundButton(title: "Try again", filled: false) { act("projectRetry", nil) }
                    RoundButton(title: "Skip", filled: false) { act("projectSkip", nil) }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(step.status == "review" || step.status == "question" ? Color.yellow.opacity(0.06) : Theme.card,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(step.status == "review" || step.status == "question" ? Color.yellow.opacity(0.25) : .clear))
    }

    private func send(_ kind: String, _ text: Binding<String>) {
        guard !text.wrappedValue.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        act(kind, text.wrappedValue)
        text.wrappedValue = ""
        changing = false
    }

    private func line(_ label: String, _ text: String) -> some View {
        (Text("\(label): ").font(.system(size: 12.5, weight: .semibold)) + Text(text).font(.system(size: 12.5)))
            .foregroundStyle(Theme.muted).lineLimit(5)
    }
}

/// A file a member made: images shown, text files' first lines, anything else by name. Click to open.
private struct FilePreview: View {
    let folder: String
    let path: String

    private var url: URL { URL(fileURLWithPath: folder).appendingPathComponent(path) }
    private var ext: String { (path as NSString).pathExtension.lowercased() }

    var body: some View {
        Button { NSWorkspace.shared.open(url) } label: {
            VStack(alignment: .leading, spacing: 6) {
                Group {
                    if ["svg", "png", "jpg", "jpeg", "gif", "webp"].contains(ext), let image = NSImage(contentsOf: url) {
                        Image(nsImage: image).resizable().scaledToFit().padding(10)
                            .frame(width: 190, height: 110)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    } else {
                        Text(snippet).font(.system(size: 9.5, design: .monospaced)).foregroundStyle(Theme.muted)
                            .frame(width: 190, height: 110, alignment: .topLeading).padding(8)
                            .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .clipped()
                    }
                }
                Text(path).font(.system(size: 11.5)).lineLimit(1).truncationMode(.middle).frame(width: 190, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open \(path)")
    }

    private var snippet: String {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return "(can't preview)" }
        return text.split(separator: "\n", omittingEmptySubsequences: false).prefix(9).joined(separator: "\n")
    }
}

/// What's in the project folder, newest first, each openable.
private struct FolderFiles: View {
    let folder: String
    let revision: Int
    @State private var files: [(path: String, date: Date)] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("In the folder").font(.system(size: 15, weight: .semibold))
            if files.isEmpty {
                Text("Nothing yet.").font(.system(size: 12.5)).foregroundStyle(Theme.muted)
            }
            ForEach(files, id: \.path) { f in
                Button { NSWorkspace.shared.open(URL(fileURLWithPath: folder).appendingPathComponent(f.path)) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: icon(f.path)).foregroundStyle(Theme.muted).frame(width: 18)
                        Text(f.path).font(.system(size: 13))
                        Spacer()
                        Text(f.date.formatted(date: .omitted, time: .shortened)).font(.system(size: 11.5)).foregroundStyle(Theme.faint)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .task(id: revision) { load() }
    }

    private func load() {
        let root = URL(fileURLWithPath: folder)
        let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey], options: [.skipsHiddenFiles])
        var out: [(String, Date)] = []
        while let url = walk?.nextObject() as? URL, out.count < 80 {
            let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            guard v?.isRegularFile == true else { continue }
            out.append((String(url.path.dropFirst(root.path.count + 1)), v?.contentModificationDate ?? .distantPast))
        }
        files = out.sorted { $0.1 > $1.1 }.map { (path: $0.0, date: $0.1) }
    }

    private func icon(_ path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "svg", "png", "jpg": "photo"
        case "html", "css": "chevron.left.forwardslash.chevron.right"
        case "js", "ts", "py", "json": "curlybraces"
        default: "doc.text"
        }
    }
}

private extension String {
    func ifEmpty(_ other: String) -> String { isEmpty ? other : self }
}
