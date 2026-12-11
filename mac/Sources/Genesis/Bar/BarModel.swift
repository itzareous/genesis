import AppKit
import Observation
import SwiftUI

/// Something that offers results for what's typed. Local ones answer at once; slower ones (Spotlight) call `changed`
/// when they have more.
@MainActor
protocol BarProvider: AnyObject {
    func items(for query: String) -> [BarItem]
    /// Empty bar: a few suggestions.
    func suggestions() -> [BarItem]
}

extension BarProvider {
    func suggestions() -> [BarItem] { [] }
}

/// The Genesis bar: a text way to use Genesis. What's typed, the results, the selection, the ⌘K actions, and a
/// conversation with Genesis shown inline.
@MainActor @Observable
final class BarModel {
    enum Mode { case search, ask }

    var query = "" { didSet { if query != oldValue { refresh() } } }
    var mode = Mode.search
    private(set) var results: [BarItem] = []
    var selected = 0
    /// The ⌘K panel, its filter and selection.
    var showActions = false
    var actionFilter = "" { didSet { actionSelected = 0 } }
    var actionSelected = 0
    /// A destructive action waiting for its second press.
    var confirming: UUID?
    /// A note in the footer for a moment ("Copied").
    var toast = ""
    /// ⌘ is down: the rows show their ⌘1–9.
    var commandHeld = false

    // Asking Genesis
    struct Turn: Identifiable {
        let id = UUID()
        var question: String
        var answer = ""
        var steps: [String] = []
        var done = false
        var error: String?
        let started = Date()
        var seconds: Double?
    }
    private(set) var turns: [Turn] = []
    var followUp = ""
    var asking: Bool { turns.last.map { !$0.done } ?? false }
    private var lastAsked = Date.distantPast
    private var lastRefreshed = ""
    private var moved = false
    private var askFirst = false

    @ObservationIgnored let genesis: Genesis
    @ObservationIgnored var providers: [BarProvider] = []
    /// Set by the panel: close it (after an action), and open a dashboard page.
    @ObservationIgnored var close: () -> Void = {}
    @ObservationIgnored var openDashboard: (DashboardView.Page?) -> Void = { _ in }
    /// Bumped when the bar opens, so the view can put the cursor back in the field.
    var opened = 0

    init(genesis: Genesis) {
        self.genesis = genesis
    }

    // MARK: Opening

    /// Each time the bar opens: a recent conversation stays (you may be coming back to it), otherwise a fresh search.
    func willOpen() {
        showActions = false
        confirming = nil
        toast = ""
        if mode == .ask, !asking, Date().timeIntervalSince(lastAsked) > 180 { backToSearch(keepQuery: false) }
        if mode == .search { query = ""; refresh() }
        opened += 1
    }

    // MARK: Results

    static let sectionOrder = ["Calculator", "Genesis", "Suggestions", "Calendar", "Applications", "System", "Web", "Clipboard", "Files", "Recent"]
    /// Fallbacks: always the last lines, without a header.
    static let fallbacks = ["genesis:ask", "web:fallback"]

    func refresh() {
        let q = query.trimmingCharacters(in: .whitespaces)
        var items: [BarItem]
        if q.isEmpty {
            items = providers.flatMap { $0.suggestions() }
        } else {
            items = providers.flatMap { $0.items(for: q) }
            // Ask Genesis: first when it reads like a question or a request (unless something matched it exactly: a sum,
            // a new event, a quicklink), otherwise the fallback at the end.
            let ask = askItem(q)
            askFirst = (looksLikeAsk(q) && !items.contains { $0.score >= 95 }) || items.isEmpty
            if askFirst {
                items.insert(ask, at: 0)
            } else {
                items.append(ask)
            }
        }
        let was = current?.id
        results = grouped(items, keepFirst: !q.isEmpty && askFirst)
        // Results that arrive late (files) don't move the selection off something you picked with the arrows.
        if q != lastRefreshed { moved = false }
        selected = moved ? (was.flatMap { id in results.firstIndex { $0.id == id } } ?? 0) : 0
        lastRefreshed = q
    }

    /// Sections in a fixed order, best match first within each; Ask Genesis stays where refresh put it.
    private func grouped(_ items: [BarItem], keepFirst: Bool) -> [BarItem] {
        let order = Self.sectionOrder
        var head: [BarItem] = []
        var rest = items
        // Ask Genesis has no section header, at the top or as the last line.
        let bare = { (x: BarItem) -> BarItem in var x = x; x.section = ""; return x }
        if keepFirst, let first = rest.first, first.id == "genesis:ask" { head = [bare(first)]; rest.removeFirst() }
        let tail = Self.fallbacks.flatMap { id in rest.filter { $0.id == id } }.map(bare)
        rest.removeAll { Self.fallbacks.contains($0.id) }
        let sorted = rest.enumerated().sorted { a, b in
            let sa = order.firstIndex(of: a.element.section) ?? order.count, sb = order.firstIndex(of: b.element.section) ?? order.count
            if sa != sb { return sa < sb }
            let pa = a.element.score + BarPicks.shared.boost(a.element.id), pb = b.element.score + BarPicks.shared.boost(b.element.id)
            if pa != pb { return pa > pb }
            return a.offset < b.offset
        }.map(\.element)
        // Each section capped, so one kind of result can't push the rest out of sight.
        var counts: [String: Int] = [:]
        let capped = sorted.filter { item in
            counts[item.section, default: 0] += 1
            return counts[item.section]! <= (item.section == "Files" ? 6 : 8)
        }
        return head + capped + tail
    }

    private static let askWords: Set<String> = ["who", "what", "when", "where", "why", "how", "which", "can", "could", "should", "would", "is", "are", "do", "does", "did", "will", "tell", "write", "draft", "find", "summarize", "summarise", "explain", "remind", "make", "plan", "help", "give", "show", "check", "send", "book", "translate", "compare", "list", "please", "hey"]

    func looksLikeAsk(_ q: String) -> Bool {
        let words = q.lowercased().split(separator: " ")
        if q.hasSuffix("?") { return true }
        if let first = words.first, Self.askWords.contains(String(first)), words.count >= 2 { return true }
        return words.count >= 5
    }

    private func askItem(_ q: String) -> BarItem {
        BarItem(id: "genesis:ask", section: "Genesis", title: "Ask Genesis", subtitle: "“\(q)”", kind: "⇥", icon: .symbol("sparkles", .accent),
                actions: [BarAction(title: "Ask Genesis", symbol: "sparkles", keepsOpen: true) { [weak self] in self?.ask(q) }])
    }

    var current: BarItem? { results.indices.contains(selected) ? results[selected] : nil }

    func move(_ by: Int) {
        if showActions {
            let n = filteredActions.count
            if n > 0 { actionSelected = (actionSelected + by + n) % n }
            return
        }
        guard !results.isEmpty else { return }
        selected = (selected + by + results.count) % results.count
        moved = true
    }

    /// ↵: the selected result's first action (or, in the ⌘K panel, the selected action).
    func runSelected() {
        if showActions {
            let list = filteredActions
            if list.indices.contains(actionSelected) { run(list[actionSelected]) }
            return
        }
        if let item = current, let a = item.actions.first { run(a) }
    }

    /// ⌘1–9: the nth result.
    func runNumber(_ n: Int) {
        guard results.indices.contains(n - 1) else { return }
        selected = n - 1
        if let a = results[n - 1].actions.first { run(a) }
    }

    func run(_ action: BarAction) {
        if action.destructive && confirming != action.id {
            confirming = action.id // asked once: the same key again does it
            flash("Press again to \(action.title.lowercased())")
            return
        }
        confirming = nil
        showActions = false
        if mode == .search, let id = current?.id { BarPicks.shared.picked(id) }
        action.run()
        if !action.keepsOpen { close() }
    }

    /// A key with modifiers: one of the selected item's action shortcuts, panel open or not.
    func shortcut(_ e: NSEvent) -> Bool {
        guard mode == .search, let item = current else { return false }
        if let a = item.actions.first(where: { $0.shortcut?.matches(e) == true }) {
            run(a)
            return true
        }
        return false
    }

    var filteredActions: [BarAction] {
        let all = mode == .ask ? answerActions : (current?.actions ?? [])
        let f = actionFilter.trimmingCharacters(in: .whitespaces)
        return f.isEmpty ? all : all.filter { barMatch(f, $0.title) > 0 }
    }

    func toggleActions() {
        if mode == .search && current == nil { return }
        showActions.toggle()
        actionFilter = ""
        actionSelected = 0
    }

    func flash(_ text: String) {
        toast = text
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.6))
            if toast == text { toast = "" }
        }
    }

    // MARK: Asking Genesis

    /// Send what's typed to Genesis; the answer streams into the bar.
    func ask(_ text: String) {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        if mode == .search { turns = [] } // a new conversation from the search field
        mode = .ask
        showActions = false
        followUp = ""
        turns.append(Turn(question: q))
        lastAsked = Date()
        genesis.askFromBar(q) { [weak self] t, m in self?.received(t, m) }
    }

    private func received(_ t: String, _ m: [String: Any]) {
        guard !turns.isEmpty else { return }
        let i = turns.count - 1
        switch t {
        case "delta":
            turns[i].answer += m["text"] as? String ?? ""
        case "tool":
            if let d = m["detail"] as? String, !d.isEmpty, turns[i].steps.last != d { turns[i].steps.append(d) }
        case "error":
            turns[i].error = m["message"] as? String ?? "Something went wrong."
        case "done":
            turns[i].done = true
            turns[i].seconds = m["secs"] as? Double ?? Date().timeIntervalSince(turns[i].started)
            if turns[i].answer.isEmpty && turns[i].error == nil && m["ok"] as? Bool == false { turns[i].error = "Genesis couldn't answer that." }
            lastAsked = Date()
        default:
            break
        }
    }

    func sendFollowUp() {
        guard !asking else { return }
        ask(followUp)
    }

    /// Esc in a conversation: back to searching, with the question in the field to edit.
    func backToSearch(keepQuery: Bool = true) {
        if asking { genesis.stop() }
        let last = turns.last?.question ?? ""
        mode = .search
        showActions = false
        turns = []
        query = keepQuery ? last : ""
        refresh()
    }

    var lastAnswer: String { turns.last(where: { !$0.answer.isEmpty })?.answer ?? "" }

    func copyAnswer() {
        guard !lastAnswer.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lastAnswer, forType: .string)
        flash("Copied")
    }

    func readAloud() {
        guard !lastAnswer.isEmpty else { return }
        genesis.say(lastAnswer)
        flash("Reading it…")
    }

    /// The ⌘K actions in a conversation.
    var answerActions: [BarAction] {
        [
            BarAction(title: "Copy Answer", symbol: "doc.on.doc", shortcut: BarShortcut(key: "c", shift: true), keepsOpen: true) { [weak self] in self?.copyAnswer() },
            BarAction(title: "Read Aloud", symbol: "speaker.wave.2", shortcut: BarShortcut(key: "r"), keepsOpen: true) { [weak self] in self?.readAloud() },
            BarAction(title: "Open in Dashboard", symbol: "macwindow", shortcut: BarShortcut(key: "↵")) { [weak self] in self?.openDashboard(.history) },
            BarAction(title: "New Question", symbol: "plus.bubble", shortcut: BarShortcut(key: "n"), keepsOpen: true) { [weak self] in self?.backToSearch(keepQuery: false) },
        ] + (asking ? [BarAction(title: "Stop", symbol: "stop.circle", shortcut: BarShortcut(key: "."), keepsOpen: true) { [weak self] in self?.genesis.stop() }] : [])
    }

    /// Approvals Genesis asks for while answering in the bar.
    func decide(_ d: String) { genesis.decide(d) }
}
