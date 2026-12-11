import Foundation

/// Your Google Chrome profiles (Chrome's Local State), for crew members that browse in your Chrome on the screen.
/// macOS's App Data protection can stop Genesis reading Chrome's folder (unless Genesis has Full Disk Access), so the
/// list is kept in data/chrome-profiles.json (the engine writes it too) and used when the live one can't be read.
@MainActor
enum ChromeProfiles {
    struct Profile: Hashable, Codable { let dir: String; let name: String; let account: String? }
    private struct Saved: Codable { var at: String?; var profiles: [Profile] }

    static var dataDir: URL?
    /// The last read was refused by macOS (not that Chrome is missing).
    private(set) static var blocked = false

    private static let localStateURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Google/Chrome/Local State")
    private static var cacheURL: URL? { dataDir?.appendingPathComponent("chrome-profiles.json") }

    private static func localState() -> [String: Any]? {
        do {
            let state = try JSONSerialization.jsonObject(with: Data(contentsOf: localStateURL)) as? [String: Any]
            blocked = false
            return state
        } catch {
            blocked = FileManager.default.fileExists(atPath: "/Applications/Google Chrome.app")
            return nil
        }
    }

    static func all() -> [Profile] {
        guard let state = localState() else {
            guard let url = cacheURL, let data = try? Data(contentsOf: url) else { return [] }
            return (try? JSONDecoder().decode(Saved.self, from: data))?.profiles ?? []
        }
        let cache = (state["profile"] as? [String: Any])?["info_cache"] as? [String: [String: Any]] ?? [:]
        let list = cache.map { dir, v in
            let account = (v["gaia_name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return Profile(dir: dir, name: v["name"] as? String ?? dir, account: account)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if let url = cacheURL, let data = try? JSONEncoder().encode(Saved(at: ISO8601DateFormatter().string(from: Date()), profiles: list)) {
            try? data.write(to: url, options: .atomic)
        }
        return list
    }

    static func lastUsed() -> String? { (localState()?["profile"] as? [String: Any])?["last_used"] as? String }

    static func name(_ dir: String?) -> String? { dir.flatMap { d in all().first { $0.dir == d }?.name } }
}
