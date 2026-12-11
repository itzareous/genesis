import Foundation

/// Today's running transcript: one JSON line per finished sentence heard, in data/days/YYYY-MM-DD.jsonl.
/// The engine summarises each finished day and then deletes its transcript.
@MainActor
final class DayLog {
    private let directory: URL
    private let day: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    init(directory: URL) {
        self.directory = directory
    }

    /// `by`: "you", "other", or nil when unknown (no voiceprint yet, or too short to tell).
    func append(_ segment: Ear.Segment, by speaker: String? = nil, score: Float? = nil) {
        var entry: [String: Any] = [
            "at": Store.iso.string(from: segment.start),
            "end": Store.iso.string(from: segment.end),
            "text": segment.text,
        ]
        if segment.addressed { entry["to"] = "genesis" }
        if let speaker { entry["by"] = speaker }
        if let score { entry["voice"] = (score * 100).rounded() / 100 } // similarity to your voiceprint, for tuning
        guard let json = try? JSONSerialization.data(withJSONObject: entry) else { return }
        let url = directory.appendingPathComponent(day.string(from: segment.start) + ".jsonl")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: json + Data([0x0A]))
    }
}
