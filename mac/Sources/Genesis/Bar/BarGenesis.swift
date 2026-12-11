import AppKit

/// Genesis itself in the bar: asking it, its dashboard pages, talking, muting.
@MainActor
final class BarGenesis: BarProvider {
    private let genesis: Genesis
    private let dashboard: (DashboardView.Page?) -> Void
    private weak var bar: BarModel?

    init(genesis: Genesis, bar: BarModel, dashboard: @escaping (DashboardView.Page?) -> Void) {
        self.genesis = genesis
        self.bar = bar
        self.dashboard = dashboard
    }

    func suggestions() -> [BarItem] {
        [BarItem(id: "genesis:ask-empty", section: "Suggestions", title: "Ask Genesis", subtitle: "Type anything and press ⇥", kind: "Genesis",
                 icon: .symbol("sparkles", .accent),
                 actions: [BarAction(title: "Ask Genesis", symbol: "sparkles", keepsOpen: true) { [weak self] in self?.bar?.flash("Type your question first") }])]
    }

    func items(for q: String) -> [BarItem] {
        var out: [BarItem] = []
        let pages: [(DashboardView.Page, String, [String])] = [
            (.home, "Open Dashboard", ["dashboard", "genesis", "home"]),
            (.today, "Today in Genesis", ["today", "transcript"]),
            (.history, "Genesis History", ["history", "conversations"]),
            (.employees, "Crew", ["crew", "employees", "members"]),
            (.projects, "Projects", ["projects"]),
            (.career, "Career", ["career", "jobs", "resume"]),
            (.memory, "Memory", ["memory", "remember"]),
            (.dictation, "Dictation", ["dictation"]),
            (.health, "Health", ["health", "problems"]),
            (.settings, "Genesis Settings", ["settings", "preferences"]),
        ]
        for (page, title, words) in pages {
            let s = max(barMatch(q, title), words.map { barMatch(q, $0) }.max() ?? 0)
            guard s >= 50 else { continue }
            out.append(BarItem(id: "genesis:page:\(page.rawValue)", section: "Genesis", title: title, kind: "Dashboard", icon: .symbol(page.icon, .accent),
                               actions: [BarAction(title: "Open", symbol: "macwindow") { [weak self] in self?.dashboard(page) }],
                               score: s))
        }
        let talk = max(barMatch(q, "Talk to Genesis"), barMatch(q, "listen"), barMatch(q, "voice"))
        if talk >= 50 {
            out.append(BarItem(id: "genesis:talk", section: "Genesis", title: "Talk to Genesis", subtitle: "Or press ⌥Space", kind: "Voice", icon: .symbol("waveform", .accent),
                               actions: [BarAction(title: "Talk", symbol: "waveform") { [weak self] in self?.genesis.toggleListening() }], score: talk))
        }
        if genesis.muted {
            let s = max(barMatch(q, "Unmute Genesis"), barMatch(q, "unmute"))
            if s >= 50 {
                out.append(BarItem(id: "genesis:unmute", section: "Genesis", title: "Unmute Genesis", subtitle: genesis.mutedLabel, kind: "Voice", icon: .symbol("speaker.wave.2.fill", .accent),
                                   actions: [BarAction(title: "Unmute", symbol: "speaker.wave.2") { [weak self] in self?.genesis.unmute() }], score: s))
            }
        } else {
            let s = max(barMatch(q, "Mute Genesis"), barMatch(q, "mute"), barMatch(q, "quiet"))
            if s >= 50 {
                out.append(BarItem(id: "genesis:mute", section: "Genesis", title: "Mute Genesis", subtitle: "Until you unmute", kind: "Voice", icon: .symbol("speaker.slash.fill", .accent),
                                   actions: [
                                       BarAction(title: "Mute", symbol: "speaker.slash") { [weak self] in self?.genesis.mute() },
                                       BarAction(title: "Mute for an Hour", symbol: "clock") { [weak self] in self?.genesis.mute(minutes: 60) },
                                       BarAction(title: "Mute for the Rest of the Day", symbol: "moon") { [weak self] in self?.genesis.mute(restOfDay: true) },
                                   ], score: s))
            }
        }
        return out
    }
}
