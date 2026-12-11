import SwiftUI

/// One of Genesis's promises to come back (data/followups.json, written by the engine's followups.ts).
struct FollowUpItem: Identifiable {
    let id: String
    let promise: String
    let watching: String
    let status: String
    let lastState: String?
    let lastAt: Date?
    let nextAt: Date?
    let deadline: Date?
    let outcome: String?
    let endedAt: Date?

    var active: Bool { status == "watching" || status == "telling" }

    static func load(root: URL) -> [FollowUpItem] {
        let url = root.appendingPathComponent("data/followups.json")
        guard let data = try? Data(contentsOf: url),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        func date(_ v: Any?) -> Date? { (v as? String).flatMap { Store.iso.date(from: $0) } }
        return list.compactMap { f in
            guard let id = f["id"] as? String else { return nil }
            let w = f["watch"] as? [String: Any] ?? [:]
            let last = f["last"] as? [String: Any]
            return FollowUpItem(
                id: id, promise: f["promise"] as? String ?? "", watching: describe(w), status: f["status"] as? String ?? "",
                lastState: last?["state"] as? String, lastAt: date(last?["at"]), nextAt: date(f["nextAt"]),
                deadline: date(f["deadline"]), outcome: f["outcome"] as? String, endedAt: date(f["endedAt"]))
        }
    }

    private static func describe(_ w: [String: Any]) -> String {
        switch w["kind"] as? String ?? "" {
        case "claude_code": return "Claude Code · \(w["window"] as? String ?? "")"
        case "crew": return (w["runId"] as? String).map { "Crew run \($0)" } ?? "\(w["member"] as? String ?? "Crew")'s next run"
        case "url": return "\(w["url"] as? String ?? "") · \(w["until"] as? String ?? "up")"
        case "command": return "$ \(w["command"] as? String ?? "")"
        default: return "A look at the time"
        }
    }
}

/// Home → Follow-ups: what Genesis promised to come back about, what it last saw, and a way to call one off.
struct FollowUpsCard: View {
    let model: Genesis
    @State private var items: [FollowUpItem] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Follow-ups").font(.system(size: 17, weight: .semibold))
                Spacer()
                let n = items.filter(\.active).count
                if n > 0 { Text("\(n) watching").font(.system(size: 13)).foregroundStyle(Theme.muted) }
            }
            let active = items.filter(\.active)
            let ended = items.filter { !$0.active }.sorted { ($0.endedAt ?? .distantPast) > ($1.endedAt ?? .distantPast) }.prefix(3)
            if active.isEmpty && ended.isEmpty {
                Text("When Genesis says it'll let you know, it shows here until it does.")
                    .font(.system(size: 13)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(active) { row($0) }
            if !ended.isEmpty {
                if !active.isEmpty { Divider().opacity(0.4) }
                ForEach(Array(ended)) { row($0) }
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .onAppear { reload() }
        .onChange(of: model.followUpRevision) { reload() }
        // The last look moves on in the background: refresh now and then while it's on screen.
        .onReceive(Timer.publish(every: 20, on: .main, in: .common).autoconnect()) { _ in reload() }
    }

    private func reload() { items = FollowUpItem.load(root: model.root) }

    private func row(_ f: FollowUpItem) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon(f)).foregroundStyle(f.active ? Theme.text : Theme.faint).frame(width: 16).padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(f.promise).font(.system(size: 14, weight: .medium)).foregroundStyle(f.active ? Theme.text : Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Text(f.watching).font(.system(size: 12)).foregroundStyle(Theme.faint).lineLimit(1).truncationMode(.middle)
                Text(detail(f)).font(.system(size: 12)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if f.active {
                Button {
                    model.cancelFollowUp(f.id)
                    items.removeAll { $0.id == f.id }
                } label: { Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)) }
                    .buttonStyle(.plain).foregroundStyle(Theme.muted).help("Don't follow up on this")
            }
        }
    }

    private func icon(_ f: FollowUpItem) -> String {
        switch f.status {
        case "watching": "eye"
        case "telling": "bell"
        case "done": "checkmark.circle"
        case "cancelled": "xmark.circle"
        default: "exclamationmark.circle"
        }
    }

    private func detail(_ f: FollowUpItem) -> String {
        let rel = RelativeDateTimeFormatter()
        rel.unitsStyle = .short
        func ago(_ d: Date?) -> String { d.map { rel.localizedString(for: $0, relativeTo: Date()) } ?? "" }
        switch f.status {
        case "watching":
            let last = f.lastState.map { "Last look \(ago(f.lastAt)): \($0)" } ?? "First look \(ago(f.nextAt))"
            let until = f.deadline.map { " · until \($0.formatted(date: .omitted, time: .shortened))" } ?? ""
            return last + until
        case "telling": return "Telling you: \(f.outcome ?? "")"
        default: return "\(f.outcome ?? f.status.capitalized) \(ago(f.endedAt))"
        }
    }
}
