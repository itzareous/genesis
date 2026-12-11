import Foundation
import Observation

/// One finished turn, as the engine writes it to data/history.jsonl.
struct Turn: Decodable, Identifiable, Hashable {
    struct Reference: Decodable, Hashable {
        let url: String
        let title: String?
        let cited: Bool?
    }

    let id: String
    let at: String
    let kind: String
    let channel: String
    let prompt: String
    let reply: String
    let tools: [String]
    let references: [Reference]
    let secs: Double
    let ok: Bool

    var date: Date { Store.iso.date(from: at) ?? .distantPast }
    var isBriefing: Bool { kind == "briefing" }
    var cited: [Reference] { references.filter { $0.cited == true } }
    var seen: [Reference] { references.filter { $0.cited != true } }
}

/// One sentence the Mac heard (data/days/YYYY-MM-DD.jsonl).
struct HeardLine: Decodable, Hashable {
    let at: String
    let text: String
    let to: String?

    var date: Date { Store.iso.date(from: at) ?? .distantPast }
    var toGenesis: Bool { to == "genesis" }
}

/// A finished day's summary (data/days/YYYY-MM-DD.md); its transcript is gone.
struct DaySummary: Identifiable, Hashable {
    let id: String // YYYY-MM-DD
    let markdown: String
}

/// One line of data/memory.md: "- fact (YYYY-MM-DD)".
struct Fact: Identifiable, Hashable {
    let id = UUID()
    var text: String
    var added: String?
}

/// Everything the dashboard shows, read from the engine's data folder.
/// Memory edits write straight to memory.md; Genesis reads it fresh on every reply.
@MainActor @Observable
final class Store {
    private(set) var turns: [Turn] = []
    private(set) var facts: [Fact] = []
    /// Facts Genesis learned by itself from a day's summary (data/learned.json), to mark them in Memory.
    private(set) var learned: Set<String> = []
    private(set) var today: [HeardLine] = []
    private(set) var summaries: [DaySummary] = []
    private let historyURL: URL
    private let memoryURL: URL
    private let daysURL: URL

    nonisolated(unsafe) static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    init(dataDir: URL) {
        historyURL = dataDir.appendingPathComponent("history.jsonl")
        memoryURL = dataDir.appendingPathComponent("memory.md")
        daysURL = dataDir.appendingPathComponent("days")
        reload()
    }

    /// How far into history.jsonl we've read: it's append-only, so a reload only parses what's new.
    @ObservationIgnored private var historyOffset: UInt64 = 0

    func reload() {
        loadNewHistory()
        facts = Self.parseMemory((try? String(contentsOf: memoryURL, encoding: .utf8)) ?? "")
        let learnedURL = memoryURL.deletingLastPathComponent().appendingPathComponent("learned.json")
        let entries = (try? JSONSerialization.jsonObject(with: Data(contentsOf: learnedURL))) as? [[String: Any]] ?? []
        learned = Set(entries.compactMap { $0["text"] as? String })
        reloadDays()
    }

    /// New lines of data/history.jsonl since last time (all of it the first time, or if the file got shorter).
    private func loadNewHistory() {
        guard let handle = try? FileHandle(forReadingFrom: historyURL) else { return }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        if size < historyOffset { historyOffset = 0; turns = [] } // replaced or trimmed: start over
        guard size > historyOffset else { return }
        try? handle.seek(toOffset: historyOffset)
        guard let data = try? handle.readToEnd(), let lastNewline = data.lastIndex(of: 0x0A) else { return }
        // Only whole lines: a line still being written is picked up next time.
        let complete = data[data.startIndex...lastNewline]
        historyOffset += UInt64(complete.count)
        let decoder = JSONDecoder()
        let fresh = complete.split(separator: 0x0A).compactMap { try? decoder.decode(Turn.self, from: Data($0)) }
        if !fresh.isEmpty { turns = fresh.reversed() + turns }
    }

    /// Today's transcript and past days' summaries.
    func reloadDays() {
        let todayURL = daysURL.appendingPathComponent(Self.today() + ".jsonl")
        let decoder = JSONDecoder()
        let lines = (try? String(contentsOf: todayURL, encoding: .utf8))?.split(separator: "\n") ?? []
        let heard = lines.compactMap { try? decoder.decode(HeardLine.self, from: Data($0.utf8)) }
        if heard.count != today.count { today = heard }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: daysURL.path)) ?? []
        let found = files.filter { $0.hasSuffix(".md") }.sorted(by: >).compactMap { name -> DaySummary? in
            guard let md = try? String(contentsOf: daysURL.appendingPathComponent(name), encoding: .utf8) else { return nil }
            return DaySummary(id: String(name.dropLast(3)), markdown: md)
        }
        if found != summaries { summaries = found }
    }

    // MARK: Memory

    func addFact(_ text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
        guard !clean.isEmpty, !facts.contains(where: { $0.text == clean }) else { return }
        facts.append(Fact(text: clean, added: Self.today()))
        saveMemory()
    }

    func updateFact(_ fact: Fact, to text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
        guard let i = facts.firstIndex(where: { $0.id == fact.id }) else { return }
        if clean.isEmpty { facts.remove(at: i) } else { facts[i].text = clean }
        saveMemory()
    }

    func deleteFact(_ fact: Fact) {
        facts.removeAll { $0.id == fact.id }
        saveMemory()
    }

    private func saveMemory() {
        let body = facts.map { f in "- \(f.text)" + (f.added.map { " (\($0))" } ?? "") }.joined(separator: "\n")
        try? (body.isEmpty ? "" : body + "\n").write(to: memoryURL, atomically: true, encoding: .utf8)
    }

    private static func parseMemory(_ text: String) -> [Fact] {
        text.split(separator: "\n").compactMap { raw in
            var line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { return nil }
            if line.hasPrefix("- ") { line.removeFirst(2) }
            var added: String?
            if let m = line.firstMatch(of: #/\s*\((\d{4}-\d{2}-\d{2})\)$/#) {
                added = String(m.1)
                line = String(line[..<m.range.lowerBound])
            }
            return Fact(text: line, added: added)
        }
    }

    private static func today() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    // MARK: Insights

    var conversations: Int { turns.filter { !$0.isBriefing }.count }
    var wordsYouSaid: Int { turns.filter { !$0.isBriefing }.reduce(0) { $0 + Self.words($1.prompt) } }
    var wordsGenesisSaid: Int { turns.reduce(0) { $0 + Self.words($1.reply) } }
    var secondsTogether: Double { turns.reduce(0) { $0 + $1.secs } }
    var pagesReferenced: Int { Set(turns.flatMap { $0.references.map(\.url) }).count }

    /// Conversations per calendar day.
    var perDay: [Date: Int] {
        let cal = Calendar.current
        return turns.reduce(into: [:]) { counts, turn in counts[cal.startOfDay(for: turn.date), default: 0] += 1 }
    }

    var activeDays: Int { perDay.count }

    var currentStreak: Int {
        let cal = Calendar.current
        let days = perDay
        var day = cal.startOfDay(for: Date())
        if days[day] == nil { day = cal.date(byAdding: .day, value: -1, to: day)! } // today not started yet
        var streak = 0
        while days[day] != nil {
            streak += 1
            day = cal.date(byAdding: .day, value: -1, to: day)!
        }
        return streak
    }

    var longestStreak: Int {
        let cal = Calendar.current
        let sorted = perDay.keys.sorted()
        var best = 0, run = 0
        var prev: Date?
        for d in sorted {
            if let p = prev, cal.date(byAdding: .day, value: 1, to: p) == d { run += 1 } else { run = 1 }
            best = max(best, run)
            prev = d
        }
        return best
    }

    /// What Genesis gets used for most: tool names (before the ":") with counts.
    var topTools: [(name: String, count: Int)] {
        var counts: [String: Int] = [:]
        for t in turns {
            for tool in t.tools {
                let name = String(tool.split(separator: ":").first ?? "")
                    .replacingOccurrences(of: "genesis · ", with: "")
                counts[name, default: 0] += 1
            }
        }
        return counts.sorted { $0.value > $1.value }.prefix(5).map { ($0.key, $0.value) }
    }

    private static func words(_ s: String) -> Int {
        s.split(whereSeparator: { $0.isWhitespace }).count
    }
}
