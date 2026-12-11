import Foundation

/// What you've dictated, kept on this Mac (data/dictation.jsonl, one line per dictation), newest first.
/// Turned off on the Dictation page, nothing is written; entries older than `keepDays` are dropped.
@MainActor @Observable
final class DictationHistory {
    struct Entry: Codable, Identifiable, Hashable {
        var id: String
        var at: Date
        /// The app the words went into.
        var app: String
        /// What the Mac's recogniser heard.
        var heard: String
        /// What went in (the same as `heard` when it wasn't cleaned up).
        var text: String
        var tidied: Bool
        /// False when the words couldn't be typed (no Accessibility permission): copy them from here instead.
        var pasted: Bool
        /// Why it went in as heard ("too slow", "offline", …) when the clean-up was on but didn't happen.
        var notCleaned: String?
        /// You changed it here (and, with learning on, the clean-up learned from it).
        var edited: Bool?

        var words: Int { text.split(whereSeparator: { $0.isWhitespace }).count }
    }

    static let keepDays = 30

    private(set) var entries: [Entry] = []
    /// How many corrections the clean-up has to learn from.
    private(set) var corrections = 0
    @ObservationIgnored private let url: URL
    /// Your fixes, for the clean-up to learn from (the engine reads it; see src/tidy.ts).
    @ObservationIgnored private let correctionsURL: URL

    init(dataDir: URL) {
        url = dataDir.appendingPathComponent("dictation.jsonl")
        correctionsURL = dataDir.appendingPathComponent("dictation-corrections.jsonl")
        load()
    }

    func load() {
        let decoder = Self.decoder
        let lines = (try? String(contentsOf: url, encoding: .utf8))?.split(separator: "\n") ?? []
        let cutoff = Date().addingTimeInterval(-Double(Self.keepDays) * 86_400)
        let all = lines.compactMap { try? decoder.decode(Entry.self, from: Data($0.utf8)) }
        entries = all.filter { $0.at >= cutoff }.reversed()
        if entries.count != all.count { save() } // old ones dropped: rewrite without them
        corrections = ((try? String(contentsOf: correctionsURL, encoding: .utf8)) ?? "").split(separator: "\n").count
    }

    func add(app: String, heard: String, text: String, tidied: Bool, pasted: Bool, notCleaned: String? = nil) {
        let entry = Entry(id: UUID().uuidString, at: Date(), app: app, heard: heard, text: text, tidied: tidied, pasted: pasted,
                          notCleaned: notCleaned)
        entries.insert(entry, at: 0)
        guard let data = try? Self.encoder.encode(entry) else { return }
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data + Data([0x0A]))
            try? handle.close()
        } else {
            try? (data + Data([0x0A])).write(to: url, options: .atomic)
        }
    }

    /// You fixed what went in. With `learn`, the clean-up gets the before and after to learn from.
    func correct(_ entry: Entry, to text: String, learn: Bool) {
        let now = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !now.isEmpty, now != entry.text, let i = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        if learn {
            let line: [String: String] = ["at": ISO8601DateFormatter().string(from: Date()), "app": entry.app,
                                          "heard": entry.heard, "was": entry.text, "now": now]
            if let data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys, .withoutEscapingSlashes]) {
                append(data, to: correctionsURL)
                corrections += 1
            }
        }
        entries[i].text = now
        entries[i].edited = true
        save()
    }

    /// The clean-up ran again on one that went in as heard.
    func cleaned(_ entry: Entry, to text: String) {
        guard let i = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        entries[i].text = text
        entries[i].tidied = text != entry.heard
        entries[i].notCleaned = nil
        save()
    }

    func forgetCorrections() {
        try? FileManager.default.removeItem(at: correctionsURL)
        corrections = 0
    }

    private func append(_ data: Data, to url: URL) {
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data + Data([0x0A]))
            try? handle.close()
        } else {
            try? (data + Data([0x0A])).write(to: url, options: .atomic)
        }
    }

    func delete(_ entry: Entry) {
        entries.removeAll { $0.id == entry.id }
        save()
    }

    func clear() {
        entries = []
        try? FileManager.default.removeItem(at: url)
    }

    /// Words dictated since `date`.
    func words(since date: Date) -> Int {
        entries.prefix { $0.at >= date }.reduce(0) { $0 + $1.words }
    }

    private func save() {
        let lines = entries.reversed().compactMap { try? Self.encoder.encode($0) }
        let data = lines.reduce(into: Data()) { $0 += $1 + Data([0x0A]) }
        if data.isEmpty { try? FileManager.default.removeItem(at: url) } else { try? data.write(to: url, options: .atomic) }
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}
