import Foundation

/// Settings → Export: copy the parts of your Genesis you pick into one zip (with a manifest of what's in it),
/// for a backup or a move to another Mac. Test files (*.test.*) and logs never go in.
enum GenesisExport {
    struct Part: Identifiable, Hashable {
        let id: String
        let title: String
        let detail: String
        /// Paths under the Genesis folder; folders are copied whole.
        let paths: [String]
        var onByDefault = true
        var warning: String? = nil
    }

    static let parts: [Part] = [
        Part(id: "settings", title: "Settings", detail: "Names, voice, listening, currency, location, systems to watch",
             paths: ["genesis.config.json"]),
        Part(id: "memory", title: "Memory and notes", detail: "What it remembers about you, what it learned, the About you notes",
             paths: ["data/memory.md", "data/learned.json", "data/persona.md"]),
        Part(id: "crew", title: "Crew", detail: "Members, their notes and their past work",
             paths: ["data/employees.json", "data/employees"]),
        Part(id: "conversations", title: "Conversations and days", detail: "Chat history, day and week summaries",
             paths: ["data/history.jsonl", "data/days", "data/weeks", "data/carryover.json"]),
        Part(id: "reminders", title: "Reminders", detail: "Reminders still to come", paths: ["data/reminders.json"]),
        Part(id: "dictation", title: "Dictation history", detail: "What you dictated", paths: ["data/dictation.jsonl"]),
        Part(id: "permissions", title: "Permissions", detail: "What you said Always to", paths: ["data/allowed.json"]),
        Part(id: "addons", title: "Watch add-ons", detail: "Your own watchers in local/watchers", paths: ["local/watchers"]),
        Part(id: "voiceprint", title: "Voiceprint", detail: "How your voice sounds to Genesis", paths: ["data/voiceprint.json"],
             onByDefault: false),
        Part(id: "phone", title: "Phone pairing", detail: "The Telegram bot and who it's paired with", paths: ["data/telegram.json"],
             onByDefault: false, warning: "Contains your bot's secret token: anyone with the file can use your bot."),
    ]

    /// The parts that have something to export on this Mac.
    static func available(root: URL) -> [Part] {
        parts.filter { $0.paths.contains { FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path) } }
    }

    /// Copy the chosen parts into a temporary folder, add manifest.json, and zip it to `destination` (ditto).
    /// Returns how many parts went in.
    static func run(root: URL, chosen: Set<String>, to destination: URL) throws -> Int {
        let fm = FileManager.default
        let stage = fm.temporaryDirectory.appendingPathComponent("genesis-export-\(UUID().uuidString)")
        let top = stage.appendingPathComponent(destination.deletingPathExtension().lastPathComponent)
        try fm.createDirectory(at: top, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stage) }

        var included: [[String: Any]] = []
        for part in parts where chosen.contains(part.id) {
            var copied: [String] = []
            for path in part.paths {
                let source = root.appendingPathComponent(path)
                guard fm.fileExists(atPath: source.path) else { continue }
                let target = top.appendingPathComponent(path)
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.copyItem(at: source, to: target)
                // Never test copies or logs.
                if let walk = fm.enumerator(at: target, includingPropertiesForKeys: nil) {
                    for case let f as URL in walk where f.lastPathComponent.contains(".test.") || f.pathExtension == "log" {
                        try? fm.removeItem(at: f)
                    }
                }
                copied.append(path)
            }
            if !copied.isEmpty { included.append(["part": part.id, "title": part.title, "paths": copied]) }
        }
        let manifest: [String: Any] = [
            "exportedBy": "Genesis",
            "exportedAt": ISO8601DateFormatter().string(from: Date()),
            "parts": included,
            "restore": "Copy these files into a Genesis folder, keeping the same paths, while Genesis is quit.",
        ]
        let data = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: top.appendingPathComponent("manifest.json"))

        try? fm.removeItem(at: destination)
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-c", "-k", "--norsrc", "--noextattr", "--noacl", "--keepParent", top.path, destination.path]
        try ditto.run()
        ditto.waitUntilExit()
        guard ditto.terminationStatus == 0 else {
            throw NSError(domain: "GenesisExport", code: Int(ditto.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: "Couldn't write the zip (ditto exited \(ditto.terminationStatus))."])
        }
        return included.count
    }
}
