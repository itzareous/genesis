import Foundation
import Observation
import ServiceManagement

/// Who this Genesis is for, read from genesis.config.json (blank until filled in on the Settings page).
struct Profile {
    var owner = ""
    var name = "Genesis"
    var city = ""
    var currencyName = ""
    var currencySymbol = ""

    static func load(root: URL) -> Profile {
        let config = (try? JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("genesis.config.json")))) as? [String: Any] ?? [:]
        let currency = config["currency"] as? [String: Any] ?? [:]
        let name = (config["name"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        return Profile(owner: (config["owner"] as? String ?? "").trimmingCharacters(in: .whitespaces),
                       name: name.isEmpty ? "Genesis" : name,
                       city: (config["location"] as? [String: Any])?["name"] as? String ?? "",
                       currencyName: currency["name"] as? String ?? "", currencySymbol: currency["symbol"] as? String ?? "")
    }
}

/// The systems to watch (genesis.config.json → watch), and the local add-ons in local/watchers/ (each file's first
/// line names it: "// Genesis watcher: the backup drive"). Described the same way as the engine's describeWatched().
struct WatchSettings {
    var sites: [String] = []
    var servers: [String] = []
    var github = false
    var everyMinutes = 10
    var addOns: [String] = []

    static func load(root: URL) -> WatchSettings {
        let config = (try? JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("genesis.config.json")))) as? [String: Any] ?? [:]
        let w = config["watch"] as? [String: Any] ?? [:]
        return WatchSettings(sites: w["sites"] as? [String] ?? [], servers: w["servers"] as? [String] ?? [],
                             github: w["github"] as? Bool ?? false, everyMinutes: w["everyMinutes"] as? Int ?? 10,
                             addOns: addOnNames(root: root))
    }

    static func addOnNames(root: URL) -> [String] {
        let dir = root.appendingPathComponent("local/watchers")
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0.hasSuffix(".ts") || $0.hasSuffix(".js") }.sorted()
        return files.map { f in
            let first = (try? String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8))?.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
            if let r = first.range(of: "Genesis watcher:") { return first[r.upperBound...].trimmingCharacters(in: .whitespaces) }
            return (f as NSString).deletingPathExtension
        }
    }

    /// "the backup drive, the server web-1, 7 websites and GitHub", or "" when nothing is watched.
    var described: String {
        var parts = addOns
        if !servers.isEmpty { parts.append(servers.count == 1 ? "the server \(servers[0])" : "\(servers.count) servers (\(servers.joined(separator: ", ")))") }
        if !sites.isEmpty { parts.append(sites.count == 1 ? "the website \(sites[0])" : "\(sites.count) websites") }
        if github { parts.append("GitHub") }
        guard parts.count > 1 else { return parts.first ?? "" }
        return parts.dropLast().joined(separator: ", ") + " and " + parts.last!
    }
}

/// The dashboard's Settings: edits genesis.config.json (keeping anything it doesn't know about) and the login item.
/// The engine reads voice, speed and location live; listening changes restart the ear.
@MainActor @Observable
final class GenesisSettings {
    struct Voice: Identifiable, Hashable {
        let id: String
        var name: String { id.split(separator: "_").last.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? id }
        var accent: String { id.hasPrefix("b") ? "British" : "American" }
        var gender: String { id.dropFirst().hasPrefix("f") ? "female" : "male" }
    }

    /// Kokoro's English voices (a = American, b = British; f/m = female/male).
    static let voices: [Voice] = """
    af_heart af_bella af_nicole af_sarah af_sky af_nova af_river af_jessica af_kore af_aoede af_alloy
    am_michael am_adam am_eric am_liam am_onyx am_echo am_fenrir am_puck
    bf_emma bf_isabella bf_alice bf_lily bm_george bm_lewis bm_daniel bm_fable
    """.split(whereSeparator: \.isWhitespace).map { Voice(id: String($0)) }

    var voice = "bf_emma"
    var speed: Double = 1.05
    var wakeWords = "genesis"
    var echoCancellation = true
    var location = ""
    var locationNote = ""
    var startAtLogin = LoginItem.enabled
    var loginNote = ""

    /// Actions you said "Always" to (data/allowed.json): allowed from then on until revoked here.
    var allowed: [String] = []

    /// Images sent on Telegram are saved in ~/Pictures/Genesis and moved to the Trash after this many days (unless kept).
    var imageDays = 7
    /// The Genesis bar (genesis.config.json → bar): clipboard history, off unless turned on.
    var barClipboard = false
    var barLinks: [BarWeb.Quicklink] = []
    var barHotkey: (key: Int, mods: Int, name: String)?
    var imagesFolder: URL {
        let dir = (raw["images"] as? [String: Any])?["dir"] as? String ?? "~/Pictures/Genesis"
        return URL(fileURLWithPath: (dir as NSString).expandingTildeInPath)
    }

    /// Dictation (genesis.config.json → dictation): on/off, the hold key, and your dictionary.
    var dictationOn = true
    var dictationKey = "control"
    /// "hold" (hold the key while you talk) or "tap" (tap to start, tap again to finish).
    var dictationMode = "hold"
    /// Claude tidies the words (punctuation, fillers, names) before they go in.
    var dictationCleanup = true
    /// The clean-up lays lists out as bullet points and long dictations in paragraphs.
    var dictationStructure = true
    /// The clean-up mends grammar slips ("I'm going to home" → "I'm going home").
    var dictationGrammar = true
    /// Your edits in Dictation → History teach the clean-up.
    var dictationLearn = true
    /// Keep what you dictate in Dashboard → Dictation (on this Mac only).
    var dictationHistory = true
    var dictionary: [String] = []
    var builtInWords: [String] {
        Genesis.builtInWords(name: raw["name"] as? String ?? "Genesis", owner: raw["owner"] as? String ?? "")
    }

    func saveDictation() {
        var d = raw["dictation"] as? [String: Any] ?? [:]
        d["enabled"] = dictationOn
        d["key"] = dictationKey
        d["mode"] = dictationMode
        d["cleanup"] = dictationCleanup
        d["structure"] = dictationStructure
        d["grammar"] = dictationGrammar
        d["learn"] = dictationLearn
        d["history"] = dictationHistory
        d["words"] = dictionary
        raw["dictation"] = d
        write()
    }

    /// Add words (comma-separated is fine); returns false if there was nothing new.
    @discardableResult
    func addWords(_ text: String) -> Bool {
        let known = Set((dictionary + builtInWords).map { $0.lowercased() })
        let new = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !known.contains($0.lowercased()) }
        guard !new.isEmpty else { return false }
        dictionary.append(contentsOf: new)
        saveDictation()
        return true
    }

    func removeWord(_ word: String) {
        dictionary.removeAll { $0 == word }
        saveDictation()
    }

    /// How Genesis works in Figma (genesis.config.json → figma.method): "connector", "svg" or "hands".
    var figmaMethod = "hands"
    /// The Figma connector's sign-in, as the engine last saw it (data/health.json → connectors).
    var figmaConnector: String? {
        let url = self.url.deletingLastPathComponent().appendingPathComponent("data/health.json")
        let health = (try? JSONSerialization.jsonObject(with: Data(contentsOf: url))) as? [String: Any]
        return (health?["connectors"] as? [String: Any])?["Figma"] as? String
    }

    // Telegram (data/telegram.json; not in the repo)
    var telegramToken = ""
    var botName = ""
    var pairCode = ""
    var pairedWith = ""
    var telegramNote = ""

    private let root: URL
    private let url: URL
    private let telegramURL: URL
    private let allowedURL: URL
    private let personaURL: URL
    private var raw: [String: Any] = [:]

    init(root: URL) {
        self.root = root
        url = root.appendingPathComponent("genesis.config.json")
        telegramURL = root.appendingPathComponent("data/telegram.json")
        allowedURL = root.appendingPathComponent("data/allowed.json")
        personaURL = root.appendingPathComponent("data/persona.md")
        load()
    }

    // MARK: You: who it's for, its name, time zone, currency, and notes on who it is

    var owner = ""
    var assistantName = "Genesis"
    var timezone = ""
    var currencyCode = ""
    var currencySymbol = ""
    var currencyName = ""
    var profileNote = ""
    var personaNotes = ""
    var personaNote = ""

    /// Save the "You" fields. Renaming the assistant adds its new name to the wake words, so it answers to it.
    /// Returns true if the wake words changed (the ear then needs a restart).
    @discardableResult
    func saveProfile() -> Bool {
        let tz = timezone.trimmingCharacters(in: .whitespaces)
        guard tz.isEmpty || TimeZone(identifier: tz) != nil else {
            profileNote = "“\(tz)” isn't a time zone. Use a name like Europe/Paris or America/New_York."
            return false
        }
        let name = assistantName.trimmingCharacters(in: .whitespaces)
        raw["owner"] = owner.trimmingCharacters(in: .whitespaces)
        raw["name"] = name.isEmpty ? "Genesis" : name
        raw["timezone"] = tz.isEmpty ? TimeZone.current.identifier : tz
        let code = currencyCode.trimmingCharacters(in: .whitespaces).uppercased()
        if code.isEmpty {
            raw.removeValue(forKey: "currency")
        } else {
            let symbol = currencySymbol.trimmingCharacters(in: .whitespaces)
            let spoken = currencyName.trimmingCharacters(in: .whitespaces)
            raw["currency"] = ["code": code, "symbol": symbol.isEmpty ? code : symbol, "name": spoken.isEmpty ? code : spoken]
        }
        var wakeChanged = false
        let wake = name.lowercased()
        if !wake.isEmpty, !wakeWordList.contains(wake) {
            wakeWords = (wakeWordList + [wake]).joined(separator: ", ")
            var voiceCfg = raw["voice"] as? [String: Any] ?? [:]
            voiceCfg["wakeWords"] = wakeWordList
            raw["voice"] = voiceCfg
            wakeChanged = true
        }
        write()
        load()
        profileNote = wakeChanged ? "Saved. It now also answers to “\(name)”." : "Saved."
        return wakeChanged
    }

    /// The notes on who the assistant is (data/persona.md): read into its instructions with each new session.
    func savePersona() {
        let text = personaNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        try? FileManager.default.createDirectory(at: personaURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if text.isEmpty {
            try? FileManager.default.removeItem(at: personaURL)
        } else {
            try? (text + "\n").write(to: personaURL, atomically: true, encoding: .utf8)
        }
        personaNote = "Saved."
    }

    private var wakeWordList: [String] {
        wakeWords.lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    // MARK: First-run setup (genesis.config.json → setup: done, the step reached, the steps skipped)

    var setupDone = false
    var setupStep = 0
    var setupSkipped: [String] = []

    func saveSetup() {
        raw["setup"] = ["done": setupDone, "step": setupStep, "skipped": setupSkipped]
        write()
    }

    // MARK: Crew permissions (the engine's src/crewPolicy.ts; it enforces them)

    struct CrewAction: Identifiable, Sendable {
        let id: String
        let label: String
        let icon: String
        /// Locked to "ask": deleting and paying always wait for your yes.
        var locked = false
    }
    nonisolated static let crewActions: [CrewAction] = [
        CrewAction(id: "drafts", label: "Write drafts (emails, messages)", icon: "square.and.pencil"),
        CrewAction(id: "files", label: "Create and edit files in the project folder", icon: "folder"),
        CrewAction(id: "apps", label: "Open apps", icon: "macwindow"),
        CrewAction(id: "screen", label: "Use apps on the screen (once per task, while you're away)", icon: "cursorarrow.click.2"),
        CrewAction(id: "send", label: "Send email and messages, share", icon: "paperplane"),
        CrewAction(id: "book", label: "Book and change calendar events", icon: "calendar"),
        CrewAction(id: "delete", label: "Delete anything", icon: "trash", locked: true),
        CrewAction(id: "pay", label: "Pay or buy anything", icon: "creditcard", locked: true),
    ]
    nonisolated static let defaultCrewPolicy = ["drafts": "allow", "files": "allow", "apps": "allow", "screen": "ask", "send": "ask", "book": "ask", "delete": "ask", "pay": "ask"]
    nonisolated static let verdicts: [(id: String, label: String)] = [("allow", "Without asking"), ("ask", "Ask first"), ("never", "Never")]

    /// Valid values only, defaults for the rest, and the locked actions always "ask" (so "delete without asking"
    /// can't be saved from here; the engine forces the same when it reads the file).
    nonisolated static func normalizedCrewPolicy(_ p: [String: Any]?, over base: [String: String] = defaultCrewPolicy) -> [String: String] {
        var out = base
        for a in crewActions {
            if let v = p?[a.id] as? String, verdicts.contains(where: { $0.id == v }) { out[a.id] = v }
        }
        for a in crewActions where a.locked { out[a.id] = "ask" }
        return out
    }

    /// The owner's crew policy straight from genesis.config.json (for the Crew editor).
    nonisolated static func crewPolicy(root: URL) -> [String: String] {
        let config = (try? JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("genesis.config.json")))) as? [String: Any] ?? [:]
        return normalizedCrewPolicy((config["crew"] as? [String: Any])?["permissions"] as? [String: Any])
    }

    var crewPolicy: [String: String] = defaultCrewPolicy
    var projectsFolder = "~/Genesis Projects"
    /// How many crew members may work at once (1–4; one at a time anyway once Claude usage passes 60%).
    var crewParallel = 2
    /// Keep the Mac from sleeping while a member works (macOS honours it on power only).
    var crewKeepAwake = true

    func saveCrew() {
        crewPolicy = Self.normalizedCrewPolicy(crewPolicy)
        var crew = raw["crew"] as? [String: Any] ?? [:]
        crew["permissions"] = crewPolicy
        let folder = projectsFolder.trimmingCharacters(in: .whitespaces)
        crew["projectsFolder"] = folder.isEmpty ? "~/Genesis Projects" : folder
        crew["parallel"] = min(4, max(1, crewParallel))
        crew["keepAwake"] = crewKeepAwake
        raw["crew"] = crew
        write()
    }

    /// The projects folder as a real path (~ expanded).
    var projectsFolderURL: URL {
        URL(fileURLWithPath: (projectsFolder as NSString).expandingTildeInPath, isDirectory: true)
    }

    // MARK: Systems to watch

    var watchSites: [String] = []
    var watchServers: [String] = []
    var watchGithub = false
    var watchEvery = 10
    var addOns: [String] = []

    /// Add websites or servers from typed text ("example.com, shop.example.com"). Returns false if nothing was new.
    @discardableResult
    func addWatched(_ text: String, servers: Bool) -> Bool {
        let items = text.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\n" }).map { item -> String in
            var t = item.trimmingCharacters(in: .whitespaces).lowercased()
            for prefix in ["https://", "http://"] where t.hasPrefix(prefix) { t.removeFirst(prefix.count) }
            while t.hasSuffix("/") { t.removeLast() }
            return t
        }.filter { !$0.isEmpty }
        var list = servers ? watchServers : watchSites
        let new = items.filter { !list.contains($0) }
        guard !new.isEmpty else { return false }
        list += new
        if servers { watchServers = list } else { watchSites = list }
        saveWatch()
        return true
    }

    func removeWatched(_ item: String, servers: Bool) {
        if servers { watchServers.removeAll { $0 == item } } else { watchSites.removeAll { $0 == item } }
        saveWatch()
    }

    /// Keeps the watch settings it doesn't show (an add-on's own, like "backups").
    func saveWatch() {
        var w = raw["watch"] as? [String: Any] ?? [:]
        w["sites"] = watchSites
        w["servers"] = watchServers
        w["github"] = watchGithub
        w["everyMinutes"] = min(max(watchEvery, 1), 240)
        raw["watch"] = w
        write()
    }

    // MARK: Telegram

    func loadTelegram() {
        let t = (try? JSONSerialization.jsonObject(with: Data(contentsOf: telegramURL))) as? [String: Any] ?? [:]
        telegramToken = t["token"] as? String ?? ""
        pairCode = t["pairCode"] as? String ?? ""
        pairedWith = t["ownerId"] != nil ? (t["ownerName"] as? String ?? "you") : ""
        botName = t["botName"] as? String ?? ""
    }

    /// Check the token with Telegram, save it, and make a pairing code to send to the bot.
    func saveTelegram() async {
        let token = telegramToken.trimmingCharacters(in: .whitespaces)
        guard !token.isEmpty, let check = URL(string: "https://api.telegram.org/bot\(token)/getMe") else { return }
        telegramNote = "Checking the token…"
        guard let (data, _) = try? await URLSession.shared.data(from: check),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["ok"] as? Bool == true,
              let bot = json["result"] as? [String: Any]
        else {
            telegramNote = "Telegram didn't accept that token. Copy it again from @BotFather."
            return
        }
        let code = String(format: "%06d", Int.random(in: 0...999_999))
        let setup: [String: Any] = ["token": token, "pairCode": code, "botName": bot["username"] as? String ?? ""]
        if let out = try? JSONSerialization.data(withJSONObject: setup, options: .prettyPrinted) {
            try? out.write(to: telegramURL, options: .atomic)
        }
        loadTelegram()
        telegramNote = ""
    }

    func unpairTelegram() {
        try? FileManager.default.removeItem(at: telegramURL)
        loadTelegram()
    }

    func load() {
        // A new install starts from the example settings: a blank Genesis, filled in on this page.
        let example = root.appendingPathComponent("genesis.config.example.json")
        if !FileManager.default.fileExists(atPath: url.path), FileManager.default.fileExists(atPath: example.path) {
            try? FileManager.default.copyItem(at: example, to: url)
        }
        raw = (try? JSONSerialization.jsonObject(with: Data(contentsOf: url))) as? [String: Any] ?? [:]
        // Blank time zone and currency: start from the Mac's own (editable here).
        var filled = false
        if (raw["timezone"] as? String ?? "").trimmingCharacters(in: .whitespaces).isEmpty {
            raw["timezone"] = TimeZone.current.identifier
            filled = true
        }
        if raw["currency"] == nil, let code = Locale.current.currency?.identifier {
            raw["currency"] = ["code": code, "symbol": Locale.current.currencySymbol ?? code,
                               "name": Locale.current.localizedString(forCurrencyCode: code) ?? code]
            filled = true
        }
        if filled && !raw.isEmpty { write() }
        owner = raw["owner"] as? String ?? ""
        // Setup: an install from before setup existed (a name is already set, and setup never recorded) counts as set
        // up. A new install records "not done" as soon as setup opens, so this never fires midway through it.
        if raw["setup"] == nil, !owner.trimmingCharacters(in: .whitespaces).isEmpty, !raw.isEmpty {
            raw["setup"] = ["done": true, "step": 0, "skipped": [String]()]
            write()
        }
        let setup = raw["setup"] as? [String: Any] ?? [:]
        setupDone = setup["done"] as? Bool ?? false
        setupStep = setup["step"] as? Int ?? 0
        setupSkipped = setup["skipped"] as? [String] ?? []
        assistantName = (raw["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Genesis"
        timezone = raw["timezone"] as? String ?? ""
        let currency = raw["currency"] as? [String: Any] ?? [:]
        currencyCode = currency["code"] as? String ?? ""
        currencySymbol = currency["symbol"] as? String ?? ""
        currencyName = currency["name"] as? String ?? ""
        personaNotes = (try? String(contentsOf: personaURL, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let w = raw["watch"] as? [String: Any] ?? [:]
        watchSites = w["sites"] as? [String] ?? []
        watchServers = w["servers"] as? [String] ?? []
        watchGithub = w["github"] as? Bool ?? false
        watchEvery = w["everyMinutes"] as? Int ?? 10
        addOns = WatchSettings.addOnNames(root: root)
        let crew = raw["crew"] as? [String: Any] ?? [:]
        crewPolicy = Self.normalizedCrewPolicy(crew["permissions"] as? [String: Any])
        projectsFolder = crew["projectsFolder"] as? String ?? "~/Genesis Projects"
        crewParallel = min(4, max(1, crew["parallel"] as? Int ?? 2))
        crewKeepAwake = crew["keepAwake"] as? Bool ?? true
        let voiceCfg = raw["voice"] as? [String: Any] ?? [:]
        let tts = voiceCfg["tts"] as? [String: Any] ?? [:]
        voice = tts["voice"] as? String ?? voice
        speed = tts["speed"] as? Double ?? speed
        wakeWords = (voiceCfg["wakeWords"] as? [String])?.joined(separator: ", ") ?? wakeWords
        echoCancellation = voiceCfg["echoCancellation"] as? Bool ?? true
        location = (raw["location"] as? [String: Any])?["name"] as? String ?? ""
        imageDays = (raw["images"] as? [String: Any])?["keepDays"] as? Int ?? 7
        let bar = raw["bar"] as? [String: Any] ?? [:]
        barClipboard = bar["clipboard"] as? Bool ?? false
        barLinks = (bar["quicklinks"] as? [[String: Any]] ?? []).compactMap { l in
            guard let k = l["key"] as? String, let u = l["url"] as? String else { return nil }
            return BarWeb.Quicklink(key: k, name: l["name"] as? String ?? k, url: u)
        }
        if let h = bar["hotkey"] as? [String: Any], let code = h["key"] as? Int, let mods = h["mods"] as? Int {
            barHotkey = (code, mods, h["name"] as? String ?? "?")
        }
        figmaMethod = (raw["figma"] as? [String: Any])?["method"] as? String ?? "hands"
        let dictation = raw["dictation"] as? [String: Any] ?? [:]
        dictationOn = dictation["enabled"] as? Bool ?? true
        dictationKey = dictation["key"] as? String ?? "control"
        dictationMode = dictation["mode"] as? String ?? "hold"
        dictationCleanup = dictation["cleanup"] as? Bool ?? true
        dictationStructure = dictation["structure"] as? Bool ?? true
        dictationGrammar = dictation["grammar"] as? Bool ?? true
        dictationLearn = dictation["learn"] as? Bool ?? true
        dictationHistory = dictation["history"] as? Bool ?? true
        dictionary = dictation["words"] as? [String] ?? []
        loadTelegram()
        loadAllowed()
    }

    // MARK: Permissions

    func loadAllowed() {
        allowed = ((try? JSONSerialization.jsonObject(with: Data(contentsOf: allowedURL))) as? [String] ?? []).sorted()
    }

    /// Ask first again for this kind of action. Returns true if something changed.
    @discardableResult
    func revoke(_ tool: String?) -> Bool {
        loadAllowed()
        let before = allowed.count
        allowed = tool.map { t in allowed.filter { $0 != t } } ?? []
        guard allowed.count != before else { return false }
        if let data = try? JSONSerialization.data(withJSONObject: allowed, options: .prettyPrinted) {
            try? data.write(to: allowedURL, options: .atomic)
        }
        return true
    }

    /// A tool's name in words: "Bash" → "Run shell commands", "mcp__claude_ai_Gmail__trash_thread" → "Gmail: trash thread".
    static func describe(_ tool: String) -> String {
        let builtIn = ["Bash": "Run shell commands on your Mac", "Write": "Create and overwrite files", "Edit": "Edit files",
                       "NotebookEdit": "Edit notebooks", "WebFetch": "Open web pages", "WebSearch": "Search the web"]
        if let words = builtIn[tool] { return words }
        let parts = tool.replacingOccurrences(of: "mcp__claude_ai_", with: "").replacingOccurrences(of: "mcp__genesis__", with: "Genesis__")
            .components(separatedBy: "__")
        guard parts.count >= 2 else { return tool }
        let service = parts[0].replacingOccurrences(of: "_", with: " ")
        let action = parts[1].replacingOccurrences(of: "_", with: " ")
        return "\(service): \(action)"
    }

    /// The engine reads it with each message about Figma.
    func saveFigma() {
        var figma = raw["figma"] as? [String: Any] ?? [:]
        figma["method"] = figmaMethod
        raw["figma"] = figma
        write()
    }

    /// The Genesis bar's settings; the app reads them at launch and as they change.
    func saveBar() {
        var bar = raw["bar"] as? [String: Any] ?? [:]
        bar["clipboard"] = barClipboard
        bar["quicklinks"] = barLinks.map { ["key": $0.key, "name": $0.name, "url": $0.url] }
        let p = BarPrefs.shared
        bar["hotkey"] = p.isDefault ? nil : ["key": p.keyCode, "mods": p.mods, "name": p.keyName]
        raw["bar"] = bar
        write()
        ClipboardHistory.shared.enabled = barClipboard
        p.customLinks = barLinks
    }

    /// How long Telegram images stay: the engine's hourly sweep reads it live.
    func saveImageDays() {
        var images = raw["images"] as? [String: Any] ?? [:]
        images["keepDays"] = min(max(imageDays, 1), 90)
        raw["images"] = images
        write()
    }

    /// Voice and speed: the engine picks them up on the next sentence.
    func saveVoice() {
        var voiceCfg = raw["voice"] as? [String: Any] ?? [:]
        var tts = voiceCfg["tts"] as? [String: Any] ?? [:]
        tts["voice"] = voice
        tts["speed"] = (speed * 100).rounded() / 100
        voiceCfg["tts"] = tts
        raw["voice"] = voiceCfg
        write()
    }

    /// Wake words and echo cancellation: the ear restarts with them.
    func saveListening() {
        var voiceCfg = raw["voice"] as? [String: Any] ?? [:]
        let words = wakeWordList
        voiceCfg["wakeWords"] = words.isEmpty ? ["genesis"] : words
        voiceCfg["echoCancellation"] = echoCancellation
        raw["voice"] = voiceCfg
        write()
    }

    /// Look the city up (Open-Meteo's free geocoder) and save its coordinates for the weather.
    func saveLocation() async {
        let name = location.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        locationNote = "Looking up \(name)…"
        var parts = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
        parts.queryItems = [.init(name: "name", value: name), .init(name: "count", value: "1")]
        guard let (data, _) = try? await URLSession.shared.data(from: parts.url!),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hit = (json["results"] as? [[String: Any]])?.first,
              let lat = hit["latitude"] as? Double, let lon = hit["longitude"] as? Double
        else {
            locationNote = "Couldn't find “\(name)”."
            return
        }
        let place = [hit["name"] as? String, hit["country"] as? String].compactMap { $0 }.joined(separator: ", ")
        raw["location"] = ["name": hit["name"] as? String ?? name, "lat": lat, "lon": lon]
        if let tz = hit["timezone"] as? String { raw["timezone"] = tz }
        write()
        location = hit["name"] as? String ?? name
        locationNote = "Weather now comes from \(place)."
    }

    func setStartAtLogin(_ on: Bool) {
        guard LoginItem.installed else {
            loginNote = "Install Genesis first (mac/build.sh --install), so it starts from Applications."
            return
        }
        do {
            try LoginItem.set(on)
            loginNote = ""
        } catch {
            loginNote = "macOS refused: \(error.localizedDescription)"
        }
        startAtLogin = LoginItem.enabled
        if on && LoginItem.needsApproval {
            loginNote = "Allow Genesis in System Settings → General → Login Items & Extensions."
        }
    }

    private func write() {
        guard let data = try? JSONSerialization.data(withJSONObject: raw, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? (data + Data("\n".utf8)).write(to: url, options: .atomic)
    }
}
