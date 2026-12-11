import SwiftUI

// MARK: - Data (the engine's src/routines.ts writes data/routines/<id>.json)

struct Routine: Decodable, Identifiable, Equatable {
    struct Input: Codable, Equatable { var name: String; var example: String }
    let id: String
    var title: String
    var when: String
    var inputs: [Input]
    var steps: [String]
    let apps: [String]
    let needs: [String]
    let status: String // drafting | draft | saved | failed
    let error: String?
    let created: String
}

@MainActor @Observable
final class RoutineStore {
    private(set) var routines: [Routine] = []
    private let dir: URL

    init(dataDir: URL) {
        dir = dataDir.appendingPathComponent("routines")
        reload()
    }

    func reload() {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        routines = files.filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(Routine.self, from: Data(contentsOf: $0)) }
            .sorted { $0.created > $1.created }
    }

    func routine(_ id: String) -> Routine? { routines.first { $0.id == id } }
}

// MARK: - On the Crew page

/// Routines: tasks you showed Genesis once. Drafts wait for your review; "Teach by watching" records a new one.
struct RoutinesSection: View {
    let model: Genesis
    let store: RoutineStore
    let open: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Routines").font(.system(size: 16, weight: .semibold))
                    Text("Show Genesis a task once and it writes it up as steps for you to check. Password fields are never recorded.")
                        .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                }
                Spacer()
                if model.teach.recording {
                    RoundButton(title: "Stop watching", icon: "stop.fill") { model.teach.stop() }
                } else {
                    RoundButton(title: "Teach by watching", filled: false, icon: "eye") { model.startTeaching() }
                }
            }
            ForEach(store.routines) { r in
                Button { open(r.id) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: r.status == "saved" ? "list.bullet.rectangle" : r.status == "drafting" ? "hourglass" : r.status == "failed" ? "exclamationmark.triangle" : "eye.circle")
                            .font(.system(size: 16)).foregroundStyle(r.status == "draft" ? .yellow : Theme.muted).frame(width: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.status == "drafting" ? "Writing up what you showed…" : r.title).font(.system(size: 14.5, weight: .semibold))
                            Text(line(r)).font(.system(size: 12.5)).foregroundStyle(r.status == "draft" ? .yellow : Theme.muted).lineLimit(1)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.system(size: 12)).foregroundStyle(Theme.faint)
                    }
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Routine \(r.title)")
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onAppear { store.reload() }
    }

    private func line(_ r: Routine) -> String {
        switch r.status {
        case "drafting": "Takes about half a minute."
        case "draft": "Ready for you to check: \(r.steps.count) steps"
        case "failed": "Couldn't write it up: \(r.error ?? "")"
        default: r.when
        }
    }
}

// MARK: - Checking one

/// A routine to review (a draft) or look at (saved): its name, when it's for, what changes each time, and the steps,
/// all editable. Save keeps it (and deletes the recording); Discard throws it away.
struct RoutineEditor: View {
    let model: Genesis
    let routine: Routine
    let back: () -> Void
    @State private var draft: Routine
    @State private var details: [String: String] = [:]

    init(model: Genesis, routine: Routine, back: @escaping () -> Void) {
        self.model = model
        self.routine = routine
        self.back = back
        _draft = State(initialValue: routine)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Button(action: back) {
                    Label("Crew", systemImage: "chevron.left").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.muted)
                }
                .buttonStyle(.plain)
                .padding(.top, 8)

                if routine.status == "drafting" {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Writing up what you showed…").font(.system(size: 15))
                    }
                } else if routine.status == "failed" {
                    Text("Couldn't write it up: \(routine.error ?? "")").font(.system(size: 15)).foregroundStyle(.orange)
                    RoundButton(title: "Discard", filled: false) { model.routineDiscard(routine.id); back() }
                } else {
                    if routine.status == "draft" {
                        Label("Check it, change anything, then save. The recording is deleted when you save or discard.", systemImage: "eye")
                            .font(.system(size: 13)).foregroundStyle(.yellow)
                    }
                    TextField("Name", text: $draft.title)
                        .textFieldStyle(.plain).font(.system(size: 30, weight: .semibold))
                        .accessibilityLabel("Routine name")
                    field("When it's for") {
                        TextField("When you'd want it done", text: $draft.when, axis: .vertical).textFieldStyle(.plain).font(.system(size: 14.5))
                    }
                    if !draft.inputs.isEmpty {
                        field("Changes each time") {
                            ForEach(draft.inputs.indices, id: \.self) { i in
                                HStack(spacing: 10) {
                                    TextField("Name", text: $draft.inputs[i].name).textFieldStyle(.plain).font(.system(size: 14, weight: .semibold)).frame(width: 180)
                                    Text("e.g.").foregroundStyle(Theme.faint)
                                    TextField("Example", text: $draft.inputs[i].example).textFieldStyle(.plain).font(.system(size: 14)).foregroundStyle(Theme.muted)
                                    if routine.status == "saved" {
                                        TextField("This time", text: Binding(get: { details[draft.inputs[i].name] ?? "" }, set: { details[draft.inputs[i].name] = $0 }))
                                            .textFieldStyle(.plain).font(.system(size: 14))
                                            .padding(.horizontal, 10).padding(.vertical, 6)
                                            .background(.white.opacity(0.06), in: Capsule()).frame(width: 200)
                                            .accessibilityLabel("This time: \(draft.inputs[i].name)")
                                    }
                                }
                            }
                        }
                    }
                    field("Steps") {
                        ForEach(draft.steps.indices, id: \.self) { i in
                            HStack(alignment: .top, spacing: 10) {
                                Text("\(i + 1).").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.muted).frame(width: 24, alignment: .trailing)
                                TextField("Step", text: $draft.steps[i], axis: .vertical).textFieldStyle(.plain).font(.system(size: 14.5))
                                    .accessibilityLabel("Step \(i + 1)")
                                Button { draft.steps.remove(at: i) } label: {
                                    Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.muted)
                                        .frame(width: 22, height: 22).background(.white.opacity(0.06), in: Circle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Remove step \(i + 1)")
                            }
                        }
                        Button { draft.steps.append("") } label: {
                            Label("Add a step", systemImage: "plus").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.muted)
                        }
                        .buttonStyle(.plain)
                    }
                    if !routine.apps.isEmpty {
                        Text("Uses \(routine.apps.joined(separator: ", "))\(routine.needs.isEmpty ? "" : " · needs \(routine.needs.map { $0 == "screen" ? "the screen" : "a browser" }.joined(separator: " and "))")")
                            .font(.system(size: 12.5)).foregroundStyle(Theme.faint)
                    }
                    HStack(spacing: 10) {
                        if routine.status == "saved" {
                            RoundButton(title: "Do it now", icon: "play.fill") { doIt() }
                            if draft != routine {
                                RoundButton(title: "Save changes", filled: false) { save() }
                            }
                            RoundButton(title: "Delete", filled: false) { model.routineDiscard(routine.id); back() }
                        } else {
                            RoundButton(title: "Save routine", icon: "checkmark") { save() }
                            RoundButton(title: "Discard", filled: false) { model.routineDiscard(routine.id); back() }
                        }
                    }
                    .padding(.top, 6)
                }
            }
            .padding(.horizontal, 28).padding(.bottom, 40)
            .frame(maxWidth: 900, alignment: .leading)
        }
        .onChange(of: routine) { draft = routine }
    }

    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted)
            content()
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func save() {
        model.routineSave(id: routine.id, title: draft.title, when: draft.when,
                          inputs: draft.inputs.map { ["name": $0.name, "example": $0.example] },
                          steps: draft.steps.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
    }

    /// Ask Genesis to do it, with this time's details (it uses run_routine and its screen tools).
    private func doIt() {
        let given = details.filter { !$0.value.trimmingCharacters(in: .whitespaces).isEmpty }
        let with = given.isEmpty ? "" : " with " + given.map { "\($0.key): \($0.value)" }.joined(separator: ", ")
        model.ask("Do my routine “\(routine.title)”\(with).")
    }
}

// MARK: - Offers: the crew offering to pick up dropped threads (the engine's src/offers.ts writes data/offers.json)

struct CrewOffer: Decodable, Identifiable {
    let id: String
    let memberId: String
    let memberName: String
    let thread: String
    let offer: String
    let source: String
    let status: String
    let until: String?

    /// Waiting for an answer now (a snoozed one comes back after its days).
    var isOpen: Bool {
        if status == "open" { return true }
        guard status == "snoozed", let until else { return false }
        let parse = ISO8601DateFormatter()
        parse.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return (parse.date(from: until) ?? .distantFuture) <= Date()
    }
}

/// "Research analyst offers: On Tuesday you said you'd compare standing desks. Shall I put together three options?"
/// with Yes, do it / Not now / No. Quiet: only shown here (and one line in the morning hello).
struct OffersSection: View {
    let model: Genesis
    let dataDir: URL
    @State private var offers: [CrewOffer] = []

    var body: some View {
        // Always something on screen (a zero-height spacer when there are no offers), so it loads when the page appears.
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: 0)
            if !offers.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("The crew offers").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted)
                    ForEach(offers) { o in
                        HStack(alignment: .center, spacing: 14) {
                            CrewDots(mood: .idle, size: 40, seed: o.memberId)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(o.memberName).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.muted)
                                Text(o.thread).font(.system(size: 13)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                                Text(o.offer).font(.system(size: 15, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 12)
                            RoundButton(title: "No", filled: false) { answer(o, "no") }
                                .accessibilityLabel("No: \(o.offer)")
                            RoundButton(title: "Not now", filled: false) { answer(o, "later") }
                                .accessibilityLabel("Not now: \(o.offer)")
                            RoundButton(title: "Yes, do it", icon: "checkmark") { answer(o, "yes") }
                                .accessibilityLabel("Yes: \(o.offer)")
                        }
                        .padding(16)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                }
            }
        }
        .onAppear(perform: reload)
        .onChange(of: model.offersRevision) { reload() }
    }

    private func reload() {
        let url = dataDir.appendingPathComponent("offers.json")
        let all = (try? JSONDecoder().decode([CrewOffer].self, from: Data(contentsOf: url))) ?? []
        offers = all.filter(\.isOpen)
    }

    private func answer(_ o: CrewOffer, _ a: String) {
        withAnimation(.easeOut(duration: 0.18)) { offers.removeAll { $0.id == o.id } }
        model.answerOffer(o.id, a)
    }
}
