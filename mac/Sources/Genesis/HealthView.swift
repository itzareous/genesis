import AppKit
import SwiftUI
import Observation

/// One line of data/problems.jsonl (written by the engine's health.ts, and by the app for engine crashes).
struct Problem: Decodable, Identifiable, Hashable {
    let at: String
    let source: String
    let summary: String
    let detail: String?
    let resolved: Bool?

    var id: String { at + summary }
    var date: Date { Store.iso.date(from: at) ?? .distantPast }
    var isResolved: Bool { resolved ?? false }

    var icon: String {
        switch source {
        case "telegram": "paperplane"
        case "employee": "person.2"
        case "voice": "waveform"
        case "usage": "gauge.with.dots.needle.67percent"
        case "engine": "cpu"
        case "systems": "server.rack"
        default: "sparkles"
        }
    }
}

/// What the Health page shows: recent problems, and data/health.json (how things stand, rewritten every minute).
@MainActor @Observable
final class HealthStore {
    private(set) var problems: [Problem] = [] // newest first
    private(set) var health: [String: Any] = [:]
    @ObservationIgnored private let problemsURL: URL
    @ObservationIgnored private let healthURL: URL
    let logsURL: URL

    init(dataDir: URL) {
        problemsURL = dataDir.appendingPathComponent("problems.jsonl")
        healthURL = dataDir.appendingPathComponent("health.json")
        logsURL = dataDir.appendingPathComponent("engine.log")
        reload()
    }

    func reload() {
        let lines = (try? String(contentsOf: problemsURL, encoding: .utf8))?.split(separator: "\n").suffix(300) ?? []
        let decoder = JSONDecoder()
        let found = lines.compactMap { try? decoder.decode(Problem.self, from: Data($0.utf8)) }.reversed()
        if Array(found) != problems { problems = Array(found) }
        health = (try? JSONSerialization.jsonObject(with: Data(contentsOf: healthURL))) as? [String: Any] ?? [:]
    }

    /// Problems in the last day that haven't come right since: the sidebar badge.
    var recentCount: Int {
        let since = Date().addingTimeInterval(-86_400)
        return problems.filter { $0.date > since && !$0.isResolved }.count
    }

    func section(_ name: String) -> [String: Any] { health[name] as? [String: Any] ?? [:] }
}

struct HealthPage: View {
    let model: Genesis
    let store: HealthStore
    @State private var open: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(alignment: .bottom) {
                    PageHeader(title: "Health", subtitle: "How Genesis is doing right now, and anything that went wrong lately.")
                    Spacer()
                    RoundButton(title: "Show logs", filled: false, icon: "doc.text.magnifyingglass") {
                        NSWorkspace.shared.activateFileViewerSelecting([store.logsURL])
                    }
                }

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 12)], spacing: 12) {
                    tile("Engine", engine.text, engine.good, "cpu")
                    tile("Telegram", telegram.text, telegram.good, "paperplane")
                    tile("Voice", voice.text, voice.good, "waveform")
                    tile("Claude usage", usage.text, usage.good, "gauge.with.dots.needle.67percent")
                    tile("Scheduled work", scheduling.text, scheduling.good, "calendar.badge.clock")
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("Problems").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted)
                    if store.problems.isEmpty {
                        Text("Nothing's gone wrong.").font(.system(size: 14)).foregroundStyle(Theme.faint)
                    }
                    ForEach(store.problems.prefix(100)) { p in
                        row(p)
                    }
                }
            }
            .padding(.horizontal, 34)
            .padding(.top, 30)
            .padding(.bottom, 30)
        }
        .scrollIndicators(.never)
        .onAppear { store.reload() }
        .onChange(of: model.revision) { store.reload() }
        .task {
            while !Task.isCancelled { // health.json changes every minute: keep the tiles current while the page is open
                try? await Task.sleep(for: .seconds(10))
                store.reload()
            }
        }
    }

    // MARK: Tiles

    private var engine: (text: String, good: Bool) {
        let e = store.section("engine")
        guard let beat = (e["beat"] as? String).flatMap(Store.iso.date(from:)) else { return ("No word from it yet", false) }
        if Date().timeIntervalSince(beat) > 180 { return ("Not responding since \(beat.formatted(date: .omitted, time: .shortened))", false) }
        let started = (e["startedAt"] as? String).flatMap(Store.iso.date(from:))
        let model = (e["model"] as? String).map { EmployeeStore.modelName($0).components(separatedBy: " ").first ?? $0 } ?? ""
        return ("Running\(started.map { " since \($0.formatted(date: .omitted, time: .shortened))" } ?? "")\(model.isEmpty ? "" : " · \(model)")", true)
    }

    private var telegram: (text: String, good: Bool) {
        let t = store.section("telegram")
        guard !t.isEmpty else { return ("Not set up", true) }
        if t["ok"] as? Bool == true { return ("Connected", true) }
        let since = (t["downSince"] as? String).flatMap(Store.iso.date(from:))
        return ("Unreachable\(since.map { " since \($0.formatted(date: .omitted, time: .shortened))" } ?? "")", false)
    }

    private var voice: (text: String, good: Bool) {
        let v = store.section("voice")
        guard let neural = v["neural"] as? Bool else { return ("Starting…", true) }
        return neural ? ("Emma (neural)", true) : ("Using the Mac's voice", false)
    }

    private var usage: (text: String, good: Bool) {
        let u = store.section("usage")
        guard let percent = u["percent"] as? Int else { return ("No reading yet", true) }
        if u["limited"] as? Bool == true { return ("Limit reached · back \(u["resets"] as? String ?? "later")", false) }
        return ("\(percent)% of \(u["window"] as? String ?? "") · resets \(u["resets"] as? String ?? "")", percent < 80)
    }

    private var scheduling: (text: String, good: Bool) {
        guard let ready = store.section("scheduling")["ready"] as? Bool else { return ("…", true) }
        return ready ? ("Ready", true) : ("Waiting: the Mac just woke, or it's offline", false)
    }

    private func tile(_ title: String, _ text: String, _ good: Bool, _ icon: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Label(title, systemImage: icon).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted)
                Spacer()
                Circle().fill(good ? Color.green : Color.orange).frame(width: 7, height: 7)
            }
            Text(text).font(.system(size: 14, weight: .medium)).lineLimit(2)
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 86, alignment: .topLeading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    // MARK: Problems

    private func row(_ p: Problem) -> some View {
        let expanded = open == p.id
        return VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.easeOut(duration: 0.18)) { open = expanded ? nil : p.id }
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: p.isResolved ? "checkmark.circle" : p.icon)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(p.isResolved ? .green : .orange)
                        .frame(width: 18)
                        .padding(.top, 2)
                    Text(p.summary).font(.system(size: 14.5)).lineLimit(expanded ? nil : 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(p.date.formatted(Calendar.current.isDateInToday(p.date) ? .dateTime.hour().minute() : .dateTime.weekday(.abbreviated).hour().minute()))
                        .font(.system(size: 12)).foregroundStyle(Theme.faint)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(p.summary)
            if expanded, let detail = p.detail, !detail.isEmpty {
                Text(detail).font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.muted)
                    .textSelection(.enabled)
                    .padding(.leading, 30)
            }
        }
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
