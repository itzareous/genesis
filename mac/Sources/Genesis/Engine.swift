import AppKit
import AVFoundation
import Foundation
import Observation

enum GenesisState: String {
    case offline, booting, idle, listening, transcribing, thinking, speaking
}

struct Approval: Identifiable, Equatable {
    let id: String
    let detail: String
    let why: String?
}

/// Owns the Node engine (src/core.ts), the microphone, and everything the widget shows.
@MainActor @Observable
final class Genesis {
    var state: GenesisState = .offline { didSet { stateChanged(from: oldValue) } }
    var heard = ""
    var reply = ""
    var activity = ""
    var errorText: String?
    var approval: Approval?
    var level: Float = 0
    /// Dictation (hold Control): on while you talk, with what's been heard so far.
    var dictating = false
    var dictationText = ""
    /// Genesis has moved to the bottom of the screen and become a bubble (from Control down until the words are in).
    var dictationShowing = false
    /// Control let go: the words are being finished.
    var dictationWorking = false
    @ObservationIgnored private var dictationWanted = false
    @ObservationIgnored private let dictationKey = DictationKey()
    @ObservationIgnored private var dictationHome: NSRect?
    @ObservationIgnored private var dictationHidHidden = false
    /// How loud Genesis's own voice is right now (drives the face's mouth).
    var voiceLevel: Float = 0
    /// Something the dots are showing (text, an icon, a ring, a countdown), until it expires.
    var display: DotDisplay?
    @ObservationIgnored private var displayTask: Task<Void, Never>?
    @ObservationIgnored private var engineCrashes: [Date] = []
    @ObservationIgnored private var earRestart: Task<Void, Never>?
    @ObservationIgnored private var chimeTask: Task<Void, Never>?
    var captionVisible = false
    var typing = false
    /// Hands-free speech is coming in (not yet known whether it's for Genesis).
    var hearing = false
    /// Just finished speaking: the next thing said is taken as a reply, no wake word needed.
    var followUp = false
    /// Screen Recording is allowed, so the dots can adapt to what's behind them (no dark backdrop needed).
    var seesScreen = false
    /// Bumped after every finished reply so the dashboard reloads history and memory.
    var revision = 0
    /// The Claude plan's usage (the busiest window), from the engine's rate-limit tracking.
    struct Usage: Equatable {
        var percent: Int
        var window: String
        var resets: String
        var limited: Bool
        var lighter: Bool
    }
    var usage: Usage?

    /// Bumped whenever an employee's run changes (queued, started, finished), so the Employees page reloads.
    var employeeRevision = 0
    /// First-run setup is open: the mic, screen prompts and the boot greeting wait until it's finished.
    var setupPending = false
    /// Bumped when a project changes (the Projects page reloads), and the engine's word on the last project action.
    var projectRevision = 0
    var projectNote = ""
    var projectNoteFor: String?
    /// Something a crew member just learned from your feedback (shown with Undo), and a counter the Crew page reloads on.
    struct Lesson: Identifiable {
        let id = UUID()
        let member: String
        let text: String
        let added: [String]
        let replaced: [[String: Any]]
    }
    var lesson: Lesson?
    var playbookRevision = 0
    /// Teach by watching (it records what you show it; the engine writes it up as a routine), and the routines.
    let teach = Teach()
    /// How many crew members are working right now (the floating dots show a small pulsing cluster while any are).
    var crewWorking = 0
    /// The pointer is over the crew cluster on the floating dots (it opens up; a click opens the Crew page).
    var crewHover = false
    /// The pointer is over the floating dots (a close button shows at the bottom of the circle).
    var widgetHover = false
    /// Closing: the dots shoot up into the menu bar before the panel hides. `dotsArrival` bumps when it's shown again,
    /// and the dots rain back down into the circle.
    var dotsLeaving = false
    var dotsArrival = 0
    /// Bumped when the crew's offers change (the Crew page reloads them).
    var offersRevision = 0
    /// Muted (meetings): Genesis says nothing out loud, and a small mark shows on the dots. The engine decides
    /// (src/mute.ts, kept through restarts) and says so; `mutedLabel` is "until 3:40 PM" or "until you unmute me".
    var muted = false
    var mutedLabel = ""
    /// Told when it's muted or unmuted (the menu bar icon dims).
    @ObservationIgnored var onMutedChange: ((Bool) -> Void)?
    var dataFolder: URL { dataDir }
    @ObservationIgnored lazy var routineStore = RoutineStore(dataDir: dataDir)

    /// What Stop the Crew did ("Stopped Logo designer, cleared 1 waiting."), shown on the Crew page for a moment.
    var crewNote = ""
    var handsFree: Bool = UserDefaults.standard.object(forKey: "handsFree") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(handsFree, forKey: "handsFree")
            // On the record, with what changed it: only you (the switch, the menu) or the microphone being turned off.
            if oldValue != handsFree { ear.log?("Listen for Genesis turned \(handsFree ? "on" : "off") by \(handsFreeChangedBy)") }
            handsFreeChangedBy = "you (the switch or the menu)"
            Task { await applyMicMode() }
        }
    }
    @ObservationIgnored private var handsFreeChangedBy = "you (the switch or the menu)"

    let root: URL
    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var stdinHandle: FileHandle?
    @ObservationIgnored private var lineBuffer = Data()
    @ObservationIgnored private var booted = false
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    @ObservationIgnored private var followUpTask: Task<Void, Never>?
    @ObservationIgnored private var dataDir: URL { root.appendingPathComponent("data") }
    @ObservationIgnored private let followUpSeconds: TimeInterval = 8
    @ObservationIgnored private lazy var ear: Ear = makeEar()
    @ObservationIgnored private lazy var voiceOut: VoiceOut = {
        let v = VoiceOut()
        v.onLevel = { [weak self] in self?.voiceLevel = $0 }
        return v
    }()
    @ObservationIgnored private lazy var dayLog = DayLog(directory: dataDir.appendingPathComponent("days"))
    @ObservationIgnored private lazy var hands = Hands()
    @ObservationIgnored private let elements = Elements()
    @ObservationIgnored private var lastShot: Capture.Shot?
    /// Where the floating widget was before it stepped aside for a click; it goes back when the task is done.
    @ObservationIgnored private var homeFrame: NSRect?
    /// Your voiceprint: tells you apart from the TV and other people.
    @ObservationIgnored lazy var voiceID = VoiceID(dataDir: dataDir)
    /// What you've dictated (Dashboard → Dictation), kept on this Mac.
    @ObservationIgnored lazy var dictations = DictationHistory(dataDir: dataDir)
    /// The Career page: jobs the career agent found, the profile, the search preferences (data/career).
    @ObservationIgnored lazy var career = CareerStore(dataDir: dataDir)
    var careerRevision = 0
    /// Bumped when Genesis's follow-ups change (Home → Follow-ups reloads).
    var followUpRevision = 0
    /// The latest word from the career agent ("Reading your resume…", "Found 3 new matches").
    var careerNote = ""
    var careerNoteError = false
    /// Resumes being read now (about a minute each), by path.
    var careerReading: [String] = []
    /// Dashboard → Dictation → "Keep a history" (genesis.config.json → dictation.history).
    @ObservationIgnored private var keepDictationHistory = true

    init() {
        Locations.prepareHome()
        root = Locations.home
        ChromeProfiles.dataDir = Locations.home.appendingPathComponent("data")
    }

    /// The listener, configured from genesis.config.json (wake words, recognition locale, names to expect).
    private func makeEar() -> Ear {
        let url = root.appendingPathComponent("genesis.config.json")
        let config = (try? JSONSerialization.jsonObject(with: Data(contentsOf: url))) as? [String: Any] ?? [:]
        let voice = config["voice"] as? [String: Any] ?? [:]
        let name = config["name"] as? String ?? "Genesis"
        let owner = config["owner"] as? String ?? ""
        let ear = Ear(locale: voice["locale"] as? String ?? "en_GB",
                      wakeWords: voice["wakeWords"] as? [String] ?? [name.lowercased()],
                      vocabulary: (Genesis.builtInWords(name: name, owner: owner) + Genesis.dictionary(config)).filter { !$0.isEmpty },
                      echoCancellation: voice["echoCancellation"] as? Bool ?? true)
        ear.onLevel = { [weak self] in self?.level = $0 }
        ear.onSpeech = { [weak self] in self?.hearing = $0 }
        ear.onAttention = { [weak self] in self?.attention($0) }
        ear.onPartial = { [weak self] text in
            guard let self else { return }
            self.duckActivity = Date()
            if self.dictating { self.dictationText = text } else { self.heard = text } // shown once the turn is sent
        }
        ear.duckOthers = !duckReasons.isEmpty // a fresh ear mid-turn keeps the music down
        ear.onCommand = { [weak self] text, how in self?.command(text, how) }
        ear.onBargeIn = { [weak self] in self?.voiceOut.stop() } // you said its name over it: go quiet now
        ear.onCutInCandidate = { [weak self] start, end, text in self?.considerCutIn(start, end, text) }
        ear.onSegment = { [weak self] in self?.logHeard($0) }
        let logURL = dataDir.appendingPathComponent("ear.log")
        Self.rotateLog(logURL)
        let logHandle = try? FileHandle(forWritingTo: logURL)
        let stamp = DateFormatter()
        stamp.dateFormat = "HH:mm:ss.SSS"
        ear.log = { line in logHandle?.write(Data("\(stamp.string(from: Date())) \(line)\n".utf8)) }
        ear.onRouteChange = { [weak self] in self?.recoverListening(after: 1) } // AirPods in, mic switched…
        ear.onFailure = { [weak self] message in
            self?.errorText = message
            self?.showCaption()
        }
        return ear
    }

    // MARK: Engine process

    func startEngine() {
        Hands.watchOwner() // your own input, told apart from Genesis's (crew members use the screen only when you're away)
        let p = Process()
        if let node = Locations.bundledTool("node") {
            // The download: its own Node runs the bundled engine; the user's data is in Application Support.
            p.executableURL = node
            p.arguments = ["dist/core.js"]
        } else {
            p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            p.arguments = ["node", "--import", "tsx", "src/core.ts"]
        }
        p.currentDirectoryURL = Locations.engine

        // The download: the Claude Console sign-in made in setup (ClaudeLogin). From source: the developer's own.
        var env = Locations.claudeEnvironment()
        env["GENESIS_HOME"] = root.path
        p.environment = env

        let out = Pipe()
        let inp = Pipe()
        p.standardOutput = out
        p.standardInput = inp
        let logURL = dataDir.appendingPathComponent("engine.log")
        try? FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        Self.rotateLog(logURL) // the last run's log is kept (engine.1.log…), not wiped: it's the evidence after a crash
        p.standardError = (try? FileHandle(forWritingTo: logURL)) ?? FileHandle.nullDevice

        out.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            Task { @MainActor in self?.consume(data) }
        }
        p.terminationHandler = { [weak self] proc in
            let code = proc.terminationStatus
            Task { @MainActor in
                guard let self else { return }
                // On the record for the Health page, with the end of the dying engine's log.
                self.recordProblem(source: "engine", summary: "The engine stopped unexpectedly (exit \(code)); restarting it",
                                   detail: Self.tail(of: logURL, lines: 40))
                self.state = .offline
                self.process = nil
                // Restart it. If it keeps dying, back off and say so instead of spinning.
                let now = Date()
                self.engineCrashes = self.engineCrashes.filter { now.timeIntervalSince($0) < 120 } + [now]
                let delay: Double = self.engineCrashes.count >= 4 ? 30 : 2
                if delay > 2 {
                    self.errorText = "Genesis's engine keeps stopping. Trying again in 30 seconds (details in data/engine.log)."
                    self.showCaption()
                }
                try? await Task.sleep(for: .seconds(delay))
                if self.process == nil { self.startEngine() }
            }
        }

        do {
            try p.run()
            process = p
            stdinHandle = inp.fileHandleForWriting
        } catch {
            errorText = "Couldn't start the engine: \(error.localizedDescription)"
            showCaption()
        }
    }

    /// engine.log → engine.1.log → engine.2.log → engine.3.log (the oldest dropped), then a fresh one.
    static func rotateLog(_ url: URL, keep: Int = 3) {
        let fm = FileManager.default
        let base = url.deletingPathExtension().path
        let ext = url.pathExtension
        try? fm.removeItem(atPath: "\(base).\(keep).\(ext)")
        for i in stride(from: keep - 1, through: 1, by: -1) {
            try? fm.moveItem(atPath: "\(base).\(i).\(ext)", toPath: "\(base).\(i + 1).\(ext)")
        }
        try? fm.moveItem(atPath: url.path, toPath: "\(base).1.\(ext)")
        fm.createFile(atPath: url.path, contents: nil)
    }

    /// The last lines of a log file.
    static func tail(of url: URL, lines: Int) -> String {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return text.split(separator: "\n", omittingEmptySubsequences: false).suffix(lines).joined(separator: "\n")
    }

    /// A line in data/problems.jsonl (the engine writes most of them; the app writes what the engine can't, like its own crash).
    func recordProblem(source: String, summary: String, detail: String = "") {
        let entry: [String: Any] = ["at": Store.iso.string(from: Date()), "source": source, "summary": summary, "detail": String(detail.suffix(2000))]
        guard let data = try? JSONSerialization.data(withJSONObject: entry) else { return }
        let url = dataDir.appendingPathComponent("problems.jsonl")
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data + Data([0x0A]))
            try? handle.close()
        } else {
            try? (data + Data([0x0A])).write(to: url)
        }
        revision += 1
    }

    /// A new Claude sign-in: the engine starts again with it (the conversation picks up where it was).
    func restartEngine() {
        process?.terminationHandler = nil
        process?.terminate()
        process = nil
        state = .offline
        startEngine()
    }

    func stopEngine() {
        process?.terminationHandler = nil
        process?.terminate()
        voiceOut.stop()
        ear.stop()
    }

    typealias Tidied = (text: String?, why: String?)
    @ObservationIgnored private var tidyWaits: [String: CheckedContinuation<Tidied, Never>] = [:]

    /// The engine tidies dictated words with Claude; text nil (use them as heard) with the reason if it's not running
    /// or doesn't answer in time. The engine's own wait grows with the length (5–12 s, src/tidy.ts) and then it sends
    /// the words back as heard; this is only a backstop.
    func tidy(_ text: String, app: String) async -> Tidied {
        guard process?.isRunning == true else { return (nil, "Genesis's engine isn't running") }
        let id = UUID().uuidString
        return await withCheckedContinuation { (c: CheckedContinuation<Tidied, Never>) in
            tidyWaits[id] = c
            send(["t": "tidy", "id": id, "text": text, "app": app])
            Task {
                try? await Task.sleep(for: .seconds(20))
                tidyWaits.removeValue(forKey: id)?.resume(returning: (nil, "no answer from the engine"))
            }
        }
    }

    private func send(_ msg: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: msg) else { return }
        stdinHandle?.write(data + Data([0x0A]))
    }

    private func consume(_ data: Data) {
        lineBuffer.append(data)
        while let nl = lineBuffer.firstIndex(of: 0x0A) {
            let line = lineBuffer[lineBuffer.startIndex..<nl]
            lineBuffer.removeSubrange(lineBuffer.startIndex...nl)
            if let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
                handle(obj)
            }
        }
    }

    private func handle(_ m: [String: Any]) {
        // A question asked in the Genesis bar: its answer goes to the bar, not the caption under the dots.
        if let sink = barSink, let t = m["t"] as? String, ["delta", "tool", "error", "done", "approval"].contains(t) {
            if t == "approval" {
                approval = Approval(id: m["id"] as? String ?? "", detail: m["detail"] as? String ?? "", why: m["why"] as? String)
                NSSound(named: "Tink")?.play()
            }
            sink(t, m)
            if t == "done" { barSink = nil; revision += 1 }
            return
        }
        switch m["t"] as? String {
        case "employeeRun":
            employeeRevision += 1
        case "project":
            projectRevision += 1
        case "career":
            careerRevision += 1
        case "followups":
            followUpRevision += 1
        case "careerReading":
            let path = m["path"] as? String ?? ""
            if m["on"] as? Bool == true { if !careerReading.contains(path) { careerReading.append(path) } } else { careerReading.removeAll { $0 == path } }
        case "careerNote":
            careerNote = m["text"] as? String ?? ""
            careerNoteError = m["error"] as? Bool ?? false
            careerRevision += 1
        case "lesson":
            lesson = Lesson(member: m["member"] as? String ?? "", text: m["text"] as? String ?? "",
                            added: m["added"] as? [String] ?? [], replaced: m["replaced"] as? [[String: Any]] ?? [])
            playbookRevision += 1
        case "playbook":
            playbookRevision += 1
        case "routine":
            routineStore.reload()
        case "offers":
            offersRevision += 1
        case "crewWorking":
            crewWorking = m["n"] as? Int ?? 0
        case "muted":
            muted = m["on"] as? Bool ?? false
            mutedLabel = m["label"] as? String ?? ""
            onMutedChange?(muted)
        case "teachStart":
            startTeaching()
        case "teachStop":
            teach.stop()
        case "crew":
            employeeRevision += 1
        case "crewStopped":
            crewNote = m["text"] as? String ?? ""
            employeeRevision += 1
        case "projectNote":
            projectNoteFor = m["id"] as? String
            projectNote = m["text"] as? String ?? ""
        case "tidied":
            let tidied = m["tidied"] as? Bool ?? false
            tidyWaits.removeValue(forKey: m["id"] as? String ?? "")?
                .resume(returning: tidied ? (m["text"] as? String ?? "", nil) : (nil, m["why"] as? String ?? "unknown"))
        case "usage":
            usage = Usage(percent: m["percent"] as? Int ?? 0, window: m["window"] as? String ?? "",
                          resets: m["resets"] as? String ?? "", limited: m["limited"] as? Bool ?? false, lighter: m["lighter"] as? Bool ?? false)
        case "ready":
            if state == .offline { state = .idle }
            guard !setupPending else { return } // finishSetup() starts listening and boots
            Task {
                let listening = await applyMicMode()
                guard !booted else { return }
                booted = true
                send(["t": "boot", "ear": listening])
            }
        case "state":
            let s = GenesisState(rawValue: m["s"] as? String ?? "") ?? .idle
            if state != .listening { state = s } // the mic owns the state while push-to-talk is open
            if s == .idle { scheduleHide() } else { hideTask?.cancel() }
        case "play":
            let id = m["id"] as? String ?? ""
            ear.speakingText = m["text"] as? String ?? ""
            voiceOut.play(URL(fileURLWithPath: m["path"] as? String ?? ""), through: ear.engine) { [weak self] in
                self?.send(["t": "played", "id": id])
            }
        case "stopAudio":
            voiceOut.stop()
        case "show":
            show(m)
        case "look":
            look(id: m["id"] as? String ?? "")
        case "elements":
            listElements(id: m["id"] as? String ?? "", app: m["app"] as? String, window: m["window"] as? String, member: m["member"] as? String)
        case "text":
            let id = m["id"] as? String ?? ""
            let app = m["app"] as? String
            let window = m["window"] as? String
            Task {
                guard Hands.allowed(prompt: m["quiet"] as? Bool != true) else {
                    return send(["t": "screenText", "id": id, "error": "Genesis needs Accessibility permission to read the screen."])
                }
                // A follow-up checking in the background (is Claude Code still working?): read the window where it
                // is, without bringing it forward, and with its own reader so Genesis's numbered controls stay put.
                if m["quiet"] as? Bool == true {
                    let reader = Elements()
                    guard reader.target(app: app, window: window) else {
                        return send(["t": "screenText", "id": id, "error": noWindow(app, window)])
                    }
                    return send(["t": "screenText", "id": id, "app": reader.appName, "text": reader.readText(app: app, window: window)])
                }
                if app != nil || window != nil {
                    guard elements.target(app: app, window: window) else {
                        return send(["t": "screenText", "id": id, "error": noWindow(app, window)])
                    }
                    await elements.bringToFront()
                }
                let text = elements.readText(app: app, window: window)
                send(["t": "screenText", "id": id, "app": elements.appName, "text": text])
            }
        case "windows":
            let id = m["id"] as? String ?? ""
            let app = m["app"] as? String
            guard Hands.allowed(prompt: true) else {
                send(["t": "windowList", "id": id, "error": "Genesis needs Accessibility permission to see windows."])
                break
            }
            let titles = elements.windowTitles(app: app)
            send(["t": "windowList", "id": id, "app": elements.appName, "windows": titles])
        case "act":
            act(m)
        case "ownerIdle":
            // How long since you last touched the mouse or keyboard (Genesis's own input doesn't count): a crew member
            // uses the screen only when you're away.
            send(["t": "ownerIdleIs", "id": m["id"] as? String ?? "", "seconds": Date().timeIntervalSince(Hands.lastOwnerInput)])
        case "screenFree":
            hands.who = nil
            hands.rest()
        case "voice":
            // While Genesis's voice is playing, the mic mostly hears Genesis: the ear drops that audio.
            let on = m["on"] as? Bool ?? false
            ear.deaf = on
            genesisTalking = on
            duckActivity = Date()
            if on { duck("turn") } // also when it speaks up by itself (a reminder, an alert)
            // "Shall I go ahead?" asked: the music comes back while it waits, and goes down again when you answer.
            else if approval != nil { unduck("turn", why: "waiting for your answer") }
            // "Shall I go ahead?": listen for the answer without needing the name.
            if !on && approval != nil { openFollowUp(seconds: 15) }
        case "approvalClosed":
            if approval?.id == m["id"] as? String { approval = nil }
        case "heard":
            if !reply.isEmpty { resetCaption() }
            heard = m["text"] as? String ?? ""
            if heard.isEmpty { reply = "I didn't catch that." }
            showCaption()
        case "delta":
            reply += m["text"] as? String ?? ""
            activity = ""
            showCaption()
        case "tool":
            activity = m["detail"] as? String ?? ""
            showCaption()
        case "approval":
            approval = Approval(id: m["id"] as? String ?? "", detail: m["detail"] as? String ?? "", why: m["why"] as? String)
            showCaption()
            NSSound(named: "Tink")?.play()
        case "error":
            errorText = m["message"] as? String
            showCaption()
        case "ignored":
            // A follow-up that wasn't meant for Genesis (TV, someone else): quietly put the caption away.
            resetCaption()
            captionVisible = false
        case "done":
            revision += 1
        default:
            break // "ignored"
        }
    }

    // MARK: Other apps' audio, lowered while Genesis listens or talks

    /// Why other apps' audio is down right now: "turn" (listening → thinking → speaking) and/or "dictation".
    @ObservationIgnored private var duckReasons: Set<String> = []
    /// Last sign of the exchange going on (you talking, its voice starting or stopping): the watchdog's clock.
    @ObservationIgnored private var duckActivity = Date()
    /// When the music went down: whatever happens, it comes back after ten minutes.
    @ObservationIgnored private var duckSince = Date()
    @ObservationIgnored private var duckWatchdog: Task<Void, Never>?
    @ObservationIgnored private var genesisTalking = false
    /// An exchange with nothing said and nothing spoken for this long gives the music back (a long tool run, a lost
    /// "idle"); it goes down again when Genesis starts talking.
    @ObservationIgnored private let duckQuietLimit: TimeInterval = 45

    private func duck(_ reason: String) {
        duckActivity = Date()
        guard duckReasons.insert(reason).inserted else { return }
        guard duckReasons.count == 1 else {
            ear.log?("other audio stays down (\(duckReasons.sorted().joined(separator: ", ")))")
            return
        }
        ear.duckOthers = true
        duckSince = Date()
        ear.log?("other audio down (\(reason))")
        duckWatchdog?.cancel()
        duckWatchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, !Task.isCancelled else { return }
                self.checkDucking()
            }
        }
    }

    private func unduck(_ reason: String, why: String) {
        guard duckReasons.remove(reason) != nil else { return }
        guard duckReasons.isEmpty else {
            ear.log?("\(reason) over (\(why)); other audio stays down (\(duckReasons.sorted().joined(separator: ", ")))")
            return
        }
        ear.duckOthers = false
        duckWatchdog?.cancel()
        duckWatchdog = nil
        ear.log?("other audio back up (\(why))")
    }

    /// The safety net: never leave the music down once the exchange or the dictation is over.
    private func checkDucking() {
        let quiet = Date().timeIntervalSince(duckActivity)
        if duckReasons.contains("turn"), !genesisTalking, quiet > duckQuietLimit {
            unduck("turn", why: "safety net: nothing said for \(Int(duckQuietLimit)) s")
        }
        if duckReasons.contains("dictation"), !dictating, !dictationWanted, !dictationWorking, quiet > 10 {
            unduck("dictation", why: "safety net: dictation already over")
        }
        // Whatever else (its voice never reported stopping, a TV talking into a push-to-talk left open): ten minutes
        // down is too long.
        if !duckReasons.isEmpty, Date().timeIntervalSince(duckSince) > 600 {
            duckReasons.removeAll()
            ear.duckOthers = false
            duckWatchdog?.cancel()
            duckWatchdog = nil
            ear.log?("other audio back up (safety net: 10 min)")
        }
    }

    // MARK: Microphone

    private func stateChanged(from old: GenesisState) {
        // While you're talking to Genesis, nothing it would bring up by itself (a reminder, an alert) cuts in.
        if state == .listening && old != .listening { send(["t": "attending", "on": true]) }
        if old == .listening && state != .listening { send(["t": "attending", "on": false]) }
        // The exchange is over (it stopped talking, or the turn was dropped): the music comes back up.
        if state == .idle || state == .offline { unduck("turn", why: state == .idle ? "done" : "engine offline") }
        if old == .speaking && state == .idle { openFollowUp() }
        if state == .idle && old != .listening { returnHome() } // finished: back to where you put it
        if state != .idle && state != .listening { followUp = false }
    }

    /// Hands-free on: listen all day (day transcript + wake word). Off: the mic only opens for push-to-talk.
    @discardableResult
    private func applyMicMode() async -> Bool {
        if handsFree {
            guard await Ear.requestAccess() else { micDenied(); return false }
            do {
                try await ear.start()
                return true
            } catch {
                micError(error)
                return false
            }
        }
        if state != .listening { ear.stop() }
        return false
    }

    private func openFollowUp(seconds: TimeInterval? = nil) {
        guard handsFree else { return }
        let seconds = seconds ?? followUpSeconds
        ear.followUpUntil = Date().addingTimeInterval(seconds)
        followUp = true
        followUpTask?.cancel()
        followUpTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            followUp = false
        }
    }

    /// The dots become a picture: text, an icon, a progress ring or a live countdown.
    func show(_ m: [String: Any]) {
        let now = Date()
        let countdown = (m["countdown"] as? Double).map { max(1, min($0, 3600)) }
        let hold = countdown ?? (m["seconds"] as? Double).map { max(2, min($0, 600)) } ?? 6
        display = DotDisplay(text: (m["text"] as? String).map { String($0.prefix(8)) },
                             icon: m["icon"] as? String,
                             progress: (m["progress"] as? Double).map { max(0, min(1, $0 / 100)) },
                             countdownTo: countdown.map { now.addingTimeInterval($0) },
                             countdownTotal: countdown ?? 0,
                             until: now.addingTimeInterval(hold + (countdown != nil ? 1.5 : 0)))
        displayTask?.cancel()
        let id = display?.id
        chimeTask?.cancel()
        if let countdown, let end = display?.countdownTo {
            // The last five seconds tick (rising), and zero chimes. Skipped if the countdown is cancelled or replaced.
            chimeTask = Task {
                for left in stride(from: min(5, Int(countdown)), through: 1, by: -1) {
                    let at = end.addingTimeInterval(-Double(left))
                    if at > Date() { try? await Task.sleep(for: .seconds(at.timeIntervalSinceNow)) }
                    guard !Task.isCancelled, display?.id == id else { return }
                    Chime.tick(left)
                }
                try? await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow)))
                guard !Task.isCancelled, display?.id == id else { return }
                Chime.done()
            }
        }
        displayTask = Task {
            try? await Task.sleep(for: .seconds(hold + (countdown != nil ? 1.5 : 0)))
            if !Task.isCancelled, display?.id == id { display = nil }
        }
    }

    /// Genesis is being addressed: react straight away, while you're still talking.
    private func attention(_ how: Ear.Trigger) {
        if how == .dictation { return } // dictation isn't talking to Genesis: leave whatever it's doing alone
        duck("turn") // down for the whole exchange: listening, thinking, speaking
        display = nil // you're talking: the dots listen instead
        // Waiting on "Shall I go ahead?": what you say next is the answer, not an interruption.
        if (state == .thinking || state == .speaking) && approval == nil { send(["t": "interrupt"]) }
        if approval != nil {
            state = .listening
            return
        }
        resetCaption()
        typing = false
        state = .listening
        dismissCaption() // listening shows in the dots themselves, not in a card
        if how == .wake { NSSound(named: "Pop")?.play() }
    }

    /// Into today's transcript, saying who spoke when the voiceprint can tell.
    private func logHeard(_ segment: Ear.Segment) {
        let pcm = ear.audio(from: segment.audioStart, to: segment.audioEnd)
        Task {
            let score = await voiceID.score(pcm)
            let owner = VoiceID.verdict(score)
            dayLog.append(segment, by: owner.map { $0 ? "you" : "other" }, score: score)
        }
    }

    /// End of turn: hand the words to the engine.
    private func command(_ text: String, _ how: Ear.Trigger) {
        level = 0
        if !handsFree { ear.stop() } // push-to-talk only: close the mic again
        if how == .dictation { return dictated(text) }
        if text.isEmpty && how != .wake {
            state = .idle
            return
        }
        if (how == .followUp || how == .mention) && voiceID.enrolled { // (a cut-in's voice was checked before it began)
            // Said without the name right after a reply, or with the name only in passing: only take it if it's your
            // voice, not the TV or a visitor.
            let span = ear.lastTurnSpan
            let pcm = ear.audio(from: span.start, to: span.end)
            Task {
                if await voiceID.isOwner(pcm) == false {
                    resetCaption()
                    captionVisible = false
                    state = .idle
                    return
                }
                dispatch(text, how)
            }
            return
        }
        dispatch(text, how)
    }

    private func dispatch(_ text: String, _ how: Ear.Trigger) {
        state = .thinking
        heard = text
        if !text.isEmpty { showCaption() }
        send(["t": "command", "text": text, "followUp": how == .followUp, "mention": how == .mention])
    }

    // MARK: Dictation (hold Control)

    /// Words the recogniser always listens for.
    static func builtInWords(name: String, owner: String) -> [String] {
        [name, owner].filter { !$0.isEmpty } // everything else is the user's own dictionary
    }

    /// Your dictionary (dashboard → Dictation): names and words to recognise and spell right.
    static func dictionary(_ config: [String: Any]) -> [String] {
        (config["dictation"] as? [String: Any])?["words"] as? [String] ?? []
    }

    /// Dictation on or off, and which key, from genesis.config.json (the dashboard writes it).
    func applyDictationSettings() {
        let url = root.appendingPathComponent("genesis.config.json")
        let config = (try? JSONSerialization.jsonObject(with: Data(contentsOf: url))) as? [String: Any] ?? [:]
        let d = config["dictation"] as? [String: Any] ?? [:]
        dictationKey.enabled = d["enabled"] as? Bool ?? true
        dictationKey.key = DictationKey.Key(rawValue: d["key"] as? String ?? "") ?? .control
        dictationKey.mode = DictationKey.Mode(rawValue: d["mode"] as? String ?? "") ?? .hold
        keepDictationHistory = d["history"] as? Bool ?? true
        if !dictationKey.enabled { cancelDictation() }
    }

    /// Watch for the dictation key being held on its own (called once at launch).
    func startDictationKey() {
        applyDictationSettings()
        dictationKey.onStart = { [weak self] in self?.startDictation() }
        dictationKey.onFinish = { [weak self] in self?.finishDictation() }
        dictationKey.onCancel = { [weak self] in self?.cancelDictation() }
        dictationKey.install()
    }

    /// Genesis glides to the bottom centre of the screen, just above the Dock, and its dots gather into a bubble.
    private func showDictation() {
        dictationWorking = false
        dictationShowing = true
        guard let panel = NSApp.windows.first(where: { $0 is FloatingPanel }), let screen = NSScreen.main else { return }
        if dictationHome == nil {
            dictationHome = homeFrame ?? panel.frame // stepped aside for a click? its real home
            dictationHidHidden = !panel.isVisible
        }
        panel.setFrameAutosaveName("") // the trip down isn't where you keep it
        panel.ignoresMouseEvents = true // never in the way of the Dock or what you're typing in
        panel.orderFrontRegardless()
        let centreY = screen.visibleFrame.minY + 16 + 30 // the bubble's middle, just above the Dock
        let target = NSRect(x: screen.frame.midX - panel.frame.width / 2, y: centreY + WidgetView.size / 2 - panel.frame.height,
                            width: panel.frame.width, height: panel.frame.height)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.45
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(target, display: true)
        }
    }

    /// Back up to where it lives, a sphere again.
    private func endDictation() {
        dictationKey.ended()
        unduck("dictation", why: "dictation over")
        dictationShowing = false
        dictationWorking = false
        guard let home = dictationHome, let panel = NSApp.windows.first(where: { $0 is FloatingPanel }) else { return }
        dictationHome = nil
        let hide = dictationHidHidden
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.5
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(home, display: true)
        }, completionHandler: {
            MainActor.assumeIsolated {
                panel.ignoresMouseEvents = false
                panel.setFrameAutosaveName("GenesisWidget")
                if hide { panel.orderOut(nil) }
            }
        })
    }

    func startDictation() {
        dictationWanted = true
        Chime.dictationStart()
        duck("dictation")
        send(["t": "dictating"]) // the engine gets the clean-up ready while you talk
        showDictation() // Genesis heads down straight away; the mic catches up
        Task {
            guard await Ear.requestAccess() else { endDictation(); return micDenied() }
            do { try await ear.start() } catch { endDictation(); micError(error); return }
            guard dictationWanted else { // let go before the mic was ready
                if !handsFree { ear.stop() }
                endDictation()
                return
            }
            dictationText = ""
            dictating = true
            ear.beginDictation()
        }
    }

    func finishDictation() {
        dictationWanted = false
        guard dictating else { return }
        dictationWorking = true
        ear.finishNow() // → command(text, .dictation) → dictated(text)
        // If the words never come back (the mic stalled), don't leave the bar up or dictation stuck on.
        Task {
            try? await Task.sleep(for: .seconds(5))
            guard dictating else { return }
            ear.log?("dictation: no words back after 5 s, giving up")
            cancelDictation()
        }
    }

    func cancelDictation() {
        dictationWanted = false
        guard dictating else { return }
        ear.cancelTurn()
        endDictation()
        dictating = false
        dictationText = ""
        level = 0
        if !handsFree { ear.stop() }
    }

    /// The words go where you're typing.
    private func dictated(_ text: String) {
        dictating = false
        dictationText = ""
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return endDictation() }
        let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
        ear.log?("dictation: \(words.count) characters into \(front)\(Hands.allowed(prompt: false) ? "" : " (no Accessibility permission: can't paste)")")
        dictationWorking = true // the bubble churns while Claude tidies the words
        Task {
            let started = Date()
            let (tidied, why) = await tidy(words, app: front)
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            ear.log?("dictation: \(tidied == nil ? "as heard (\(why ?? "?"))" : "tidied") (\(ms) ms)")
            let final = tidied ?? words
            guard !final.isEmpty else { return endDictation() } // only "um": nothing to put in
            // Without Accessibility the paste can't happen: the words are kept in the history to copy from there.
            let pasted = Hands.allowed(prompt: false)
            await Paster.insert(final)
            // Clean-up on but it didn't happen: say so, so the raw words aren't a surprise.
            let skipped = tidied == nil && why != "off" && why != "empty" ? why : nil
            if keepDictationHistory {
                dictations.add(app: front, heard: words, text: final, tidied: tidied != nil && tidied != words, pasted: pasted,
                               notCleaned: skipped)
            }
            Chime.dictationDone()
            endDictation()
            if let skipped { notCleaned(skipped) }
        }
    }

    // MARK: Actions

    /// Click or ⌥Space: push-to-talk, or interrupt Genesis if it's mid-reply.
    func toggleListening() {
        if state == .listening { ear.finishNow(); return }
        if state == .thinking || state == .speaking || state == .booting { send(["t": "interrupt"]) }
        Task {
            guard await Ear.requestAccess() else { return micDenied() }
            do {
                try await ear.start()
                ear.beginPushToTalk()
                NSSound(named: "Pop")?.play()
            } catch { micError(error) }
        }
    }

    private func cancelListening() {
        guard state == .listening else { return }
        ear.cancelTurn()
        level = 0
        state = .idle
        if !handsFree { ear.stop() }
    }

    /// Where the answer to a question from the Genesis bar goes, while it's coming in.
    @ObservationIgnored private var barSink: ((String, [String: Any]) -> Void)?

    /// The Genesis bar: ask, with the answer (text, tool steps, approvals, done) sent to `sink` instead of the caption.
    func askFromBar(_ text: String, sink: @escaping (String, [String: Any]) -> Void) {
        barSink = sink
        send(["t": "ask", "text": text, "channel": "text"])
    }

    /// Read something aloud in Genesis's voice (the bar's Read Aloud).
    func say(_ text: String) {
        send(["t": "preview", "text": text])
    }

    func submit(text: String, channel: String = "text") {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        resetCaption()
        heard = trimmed
        typing = false
        send(["t": "ask", "text": trimmed, "channel": channel])
        showCaption()
    }

    /// Employees page: run this employee now, on this task (empty: its usual job).
    func runEmployee(_ id: String, task: String) {
        send(["t": "runEmployee", "id": id, "task": task.trimmingCharacters(in: .whitespacesAndNewlines)])
    }

    /// Employees page: approve or decline something an employee asked for.
    /// Career page: add a resume (a new version; the first is the default).
    func careerImport(_ url: URL) {
        careerNoteError = false
        careerNote = ""
        careerReading.append(url.path) // shown at once; the engine confirms it
        send(["t": "careerImport", "path": url.path])
    }

    /// Career page → Profile (and setup): "build" the Wikipedia-style profile (optionally with links to keep first),
    /// "approve" it (on), or save "corrections" (text).
    func careerBio(_ op: String, _ extra: [String: Any] = [:]) {
        careerNoteError = false
        send(["t": "careerBio", "op": op].merging(extra) { a, _ in a })
    }

    /// Career page → Profile: "rename" (with a name), "default" or "remove" a resume version.
    func careerResume(_ id: String, _ op: String, name: String = "") {
        careerNoteError = false
        send(["t": "careerResume", "id": id, "op": op, "name": name])
    }

    /// Career page: the resume version to apply to a job with.
    func careerJobResume(_ id: String, resume: String) {
        careerNoteError = false
        send(["t": "careerJobResume", "id": id, "resume": resume])
    }

    /// Career page: look for jobs now.
    func careerRun() {
        careerNoteError = false
        careerNote = ""
        send(["t": "careerRun"])
    }

    /// Career page: i (interested), s (save), x (skip, with an optional reason), or a stage (applied, interview…).
    func careerJob(_ id: String, _ what: String, feedback: String = "") {
        var msg: [String: Any] = ["t": "careerJob", "id": id, "what": what]
        let f = feedback.trimmingCharacters(in: .whitespacesAndNewlines)
        if !f.isEmpty { msg["feedback"] = f }
        send(msg)
    }

    /// Career page → Companies: a status (interested, reached out, replied, skipped, new), "people" (find who decides there),
    /// or "draft" (a note to one person, which the owner sends themselves).
    func careerCompany(_ id: String, _ what: String, person: String = "", feedback: String = "") {
        var msg: [String: Any] = ["t": "careerCompany", "id": id, "what": what]
        if !person.isEmpty { msg["person"] = person }
        let f = feedback.trimmingCharacters(in: .whitespacesAndNewlines)
        if !f.isEmpty { msg["feedback"] = f }
        careerNoteError = false
        send(msg)
    }

    /// Career page → Companies: the owner's own changes. op add (id = website; name), edit (fields), remove,
    /// person (was = its old name, "" for new; fields name, title, email, linkedin), removePerson (was).
    func careerCompanyEdit(_ id: String, _ op: String, _ fields: [String: Any] = [:], was: String = "") {
        careerNoteError = false
        send(["t": "careerCompanyEdit", "id": id, "op": op, "fields": fields, "was": was])
    }

    /// Career page → Companies: have the company scout look now.
    func cancelFollowUp(_ id: String) {
        send(["t": "followUpCancel", "id": id])
    }

    /// The Genesis bar: call a reminder off.
    func cancelReminder(_ id: String) {
        send(["t": "reminderCancel", "id": id])
    }

    func careerScout() {
        careerNoteError = false
        send(["t": "careerScout"])
    }

    /// Career page → About you: op add (kind, text), keep / edit / remove (id), answer (key, value), build.
    func careerAbout(_ op: String, _ fields: [String: String] = [:]) {
        var msg: [String: Any] = ["t": "careerAbout", "op": op]
        for (k, v) in fields { msg[k] = v }
        careerNoteError = false
        send(msg)
    }

    /// Projects page: plan a goal (a draft; nothing runs until it's approved).
    func planProject(_ goal: String) {
        send(["t": "projectPlan", "goal": goal.trimmingCharacters(in: .whitespacesAndNewlines)])
    }

    /// Approve a plan, with the owner's edits (title and steps as the engine takes them).
    func approveProject(_ id: String, title: String, steps: [[String: Any]], reviewHandoffs: Bool = true) {
        send(["t": "projectApprove", "id": id, "title": title, "steps": steps, "reviewHandoffs": reviewHandoffs])
    }

    /// projectCancel, projectStop, projectAnswer, projectRetry, projectSkip, projectContinue, projectChange.
    func projectAction(_ kind: String, id: String, step: String? = nil, answer: String? = nil, change: String? = nil) {
        var m: [String: Any] = ["t": kind, "id": id]
        if let step { m["step"] = step }
        if let answer { m["answer"] = answer }
        if let change { m["change"] = change }
        send(m)
    }

    func decideEmployee(run: String, proposal: String, approve: Bool, why: String = "") {
        send(["t": "employeeDecision", "run": run, "proposal": proposal, "decision": approve ? "approve" : "decline", "why": why])
    }

    /// Start Teach by watching (from the Crew page, the menu bar, or "watch me").
    func startTeaching() {
        if let problem = teach.start(dataDir: dataDir) {
            errorText = problem
            showCaption()
        }
    }

    /// A recording finished: the engine writes it up as a draft routine.
    func recordingFinished(id: String, dir: URL) {
        send(["t": "recording", "id": id, "dir": dir.path])
    }

    func routineSave(id: String, title: String, when: String, inputs: [[String: String]], steps: [String]) {
        send(["t": "routineSave", "id": id, "title": title, "when": when, "inputs": inputs, "steps": steps])
    }

    /// An offer from the crew: "yes" (it starts now), "later" (back in 3 days) or "no" (never again).
    func answerOffer(_ id: String, _ answer: String) {
        send(["t": "offerAnswer", "id": id, "answer": answer])
    }

    func routineDiscard(_ id: String) {
        send(["t": "routineDiscard", "id": id])
    }

    /// Ask Genesis something as if typed (e.g. "Do my routine …" from the routine's page).
    func ask(_ text: String) {
        submit(text: text)
    }

    /// Open a member's own browser visibly, so you can sign it into sites (the engine answers in crewNote).
    func showBrowser(_ member: String) {
        crewNote = "Opening its browser… (the first time, it's downloaded: about 150 MB)"
        send(["t": "showBrowser", "member": member])
    }

    /// Mute Genesis's voice: for some minutes, the rest of the day, or (neither) until unmuted. Right-click on the dots,
    /// the menu bar, or "Genesis, mute" by voice.
    func mute(minutes: Int? = nil, restOfDay: Bool = false) {
        var m: [String: Any] = ["t": "mute"]
        if let minutes { m["minutes"] = minutes }
        if restOfDay { m["until"] = "day" }
        send(m)
    }

    func unmute() { send(["t": "unmute"]) }

    /// Stop the Crew: every running member stops, the queue is cleared, their browsers and screen use end.
    func stopCrew() {
        crewNote = "Stopping the crew…"
        send(["t": "stopCrew"])
    }

    // MARK: Crew playbooks ("how you like it"; the engine's src/playbook.ts)

    func playbookAdd(member: String, text: String) {
        send(["t": "playbookAdd", "member": member, "text": text])
    }

    func playbookEdit(member: String, rule: String, text: String) {
        send(["t": "playbookEdit", "member": member, "rule": rule, "text": text])
    }

    func playbookRemove(member: String, rules: [String]) {
        send(["t": "playbookRemove", "member": member, "rules": rules])
    }

    /// Undo what was just learned: it's removed, and any rule it replaced comes back.
    func undoLesson() {
        guard let l = lesson else { return }
        send(["t": "playbookRemove", "member": l.member, "rules": l.added, "restore": l.replaced])
        lesson = nil
    }

    func startTyping() {
        cancelListening()
        resetCaption()
        typing = true
        showCaption()
    }

    func decide(_ decision: String) {
        guard let a = approval else { return }
        send(["t": "approve", "id": a.id, "decision": decision])
        approval = nil
    }

    func stop() {
        cancelListening()
        approval = nil
        send(["t": "interrupt"])
    }

    // MARK: Eyes and hands (computer use)

    private func look(id: String) {
        Task {
            do {
                let url = dataDir.appendingPathComponent("look-\(id.prefix(8)).jpg")
                let shot = try await Capture.mainDisplay(to: url)
                lastShot = shot
                send(["t": "looked", "id": id, "path": shot.url.path, "width": shot.width, "height": shot.height])
            } catch {
                send(["t": "looked", "id": id, "error": "Couldn't see the screen: \(error.localizedDescription). Genesis needs Screen Recording permission."])
            }
        }
    }

    /// Screen points ↔ the pixels of Genesis's screenshots (so elements and screenshots share one coordinate space).
    private func toPixels(_ p: CGPoint) -> CGPoint {
        let screen = lastShot?.screen ?? CGDisplayBounds(CGMainDisplayID())
        let width = Double(lastShot?.width ?? min(Capture.maxWidth, Int(screen.width)))
        let height = Double(lastShot?.height ?? Int(Double(width) * screen.height / screen.width))
        return CGPoint(x: ((p.x - screen.minX) / screen.width * width).rounded(), y: ((p.y - screen.minY) / screen.height * height).rounded())
    }

    private func noWindow(_ app: String?, _ window: String?) -> String {
        "There's no \(app ?? "app") window titled like “\(window ?? "")”. List the windows and use one of those titles."
    }

    /// A point (global, top-left origin) on one of Genesis's own windows: the dashboard, setup, the floating dots.
    /// The click-through overlay that draws the hands doesn't count.
    static func insideGenesis(_ p: CGPoint) -> Bool {
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let cocoa = CGPoint(x: p.x, y: top - p.y)
        return NSApp.windows.contains { $0.isVisible && !$0.ignoresMouseEvents && $0.alphaValue > 0.05 && $0.frame.contains(cocoa) }
    }

    private func listElements(id: String, app: String?, window: String? = nil, member: String? = nil) {
        if member != nil, (app ?? "").lowercased().contains("genesis") || (app == nil && NSApp.isActive) {
            return send(["t": "elementsList", "id": id, "error": "Crew members can't use Genesis itself. Name the app you're working in."])
        }
        guard Hands.allowed(prompt: true) else {
            return send(["t": "elementsList", "id": id, "error": "Genesis needs Accessibility permission to read the screen's controls."])
        }
        Task {
        var found = elements.scan(app: app, window: window)
        if elements.windowMissing { return send(["t": "elementsList", "id": id, "error": noWindow(app, window)]) }
        if app != nil || window != nil {
            // Working in a named app or window: bring it forward first, then read it as it now looks.
            await elements.bringToFront()
            found = elements.scan(app: app, window: window)
        }
        let list: [[String: Any]] = found.enumerated().map { i, item in
            let c = toPixels(CGPoint(x: item.frame.midX, y: item.frame.midY))
            return ["n": i, "role": item.role, "label": item.label, "x": c.x, "y": c.y]
        }
        send(["t": "elementsList", "id": id, "app": elements.appName, "elements": list])
        }
    }

    /// Click, type, press keys or scroll; the dots fly to the spot first. Coordinates are in the last screenshot's pixels.
    private func act(_ m: [String: Any]) {
        let id = m["id"] as? String ?? ""
        let reply = { [weak self] (error: String?) in
            var msg: [String: Any] = ["t": "acted", "id": id, "ok": error == nil]
            if let error { msg["error"] = error }
            self?.send(msg)
        }
        guard Hands.allowed(prompt: true) else {
            return reply("Genesis needs Accessibility permission to use the mouse and keyboard: System Settings → Privacy & Security → Accessibility → turn on Genesis.")
        }
        let action = m["action"] as? String ?? ""
        var target: CGPoint?
        let element = m["element"] as? Int
        if let element {
            guard element >= 0, element < elements.items.count else { return reply("No element \(element): list the screen's elements again.") }
            let f = elements.items[element].frame
            target = CGPoint(x: f.midX, y: f.midY)
        }
        if let x = m["x"] as? Double, let y = m["y"] as? Double {
            guard let shot = lastShot else { return reply("Look at the screen first, so coordinates mean something.") }
            target = CGPoint(x: shot.screen.minX + x / Double(shot.width) * shot.screen.width,
                             y: shot.screen.minY + y / Double(shot.height) * shot.screen.height)
        }
        let member = m["member"] as? String // a crew member's hands (its name under the dots), or Genesis's own
        // Crew members never touch Genesis itself (its switches, settings, approvals): not in its windows, and no typing
        // or keys while it's the app in front.
        if member != nil {
            if let target, Self.insideGenesis(target) {
                return reply("That's in Genesis's own window: crew members can't use Genesis itself. Work in another app.")
            }
            if target == nil, NSApp.isActive {
                return reply("Genesis is the app in front: bring the app you're working in to the front first (screen_elements with its name).")
            }
            if element != nil, elements.appName == ProcessInfo.processInfo.processName {
                return reply("Those are Genesis's own controls: crew members can't use Genesis itself.")
            }
        }
        Task {
            hands.who = member
            if element != nil { await elements.bringToFront() } // act where you can see it (and Genesis can check it)
            if let target, action != "type", action != "key" { await stepAside(from: target) }
            // Genesis's dots come from its sphere; a member's appear by the spot, as if from off to the side.
            if let target { await hands.fly(from: member == nil ? sphereCentre() : CGPoint(x: target.x - 90, y: target.y - 70), to: target) }
            switch action {
            case "click", "double_click", "right_click":
                guard let target else { return reply("A click needs x and y.") }
                await hands.press()
                Hands.click(at: target, right: action == "right_click", count: action == "double_click" ? 2 : 1)
            case "type":
                Hands.type(m["text"] as? String ?? "")
            case "key":
                guard Hands.press(m["keys"] as? String ?? "") else { hands.rest(); return reply("Unknown key: \(m["keys"] ?? "")") }
            case "scroll":
                Hands.scroll(dx: m["dx"] as? Int ?? 0, dy: m["dy"] as? Int ?? 0, at: target)
            case "move":
                break
            case "type_into":
                // Type into one named window (e.g. a Claude Code session), never whatever happens to be in front.
                let app = m["app"] as? String
                let window = m["window"] as? String
                guard elements.target(app: app, window: window) else { hands.rest(); return reply(noWindow(app, window)) }
                // Checks the window really has the keyboard first, and that the words showed up before pressing Return.
                if let problem = await elements.typeInto(m["text"] as? String ?? "", submit: m["submit"] as? Bool == true) {
                    hands.rest()
                    return reply("\(problem).")
                }
            case "press":
                guard let element, let target else { return reply("press needs an element number.") }
                await hands.press()
                if !elements.press(element) { Hands.click(at: target) } // not pressable the accessible way: a real click
            case "set_text":
                guard let element, let target else { return reply("set_text needs an element number.") }
                let text = m["text"] as? String ?? ""
                await hands.press()
                if !elements.setText(element, text) {
                    Hands.click(at: target)
                    try? await Task.sleep(for: .milliseconds(120))
                    _ = Hands.press("cmd+a")
                    Hands.type(text)
                }
            default:
                hands.rest()
                return reply("Unknown action \(action)")
            }
            hands.rest()
            reply(nil)
        }
    }

    /// If Genesis's own widget covers the spot it's about to press, glide out of the way first
    /// (its windows aren't in the screenshot, so otherwise it would click itself).
    private func stepAside(from target: CGPoint) async {
        guard let panel = NSApp.windows.first(where: { $0 is FloatingPanel }),
              let screen = panel.screen ?? NSScreen.main else { return }
        let main = NSScreen.screens.first?.frame.height ?? 0
        let point = NSPoint(x: target.x, y: main - target.y) // Cocoa coordinates
        var frame = panel.frame
        guard frame.insetBy(dx: -24, dy: -24).contains(point) else { return }
        homeFrame = homeFrame ?? frame
        let visible = screen.visibleFrame
        let roomRight = visible.maxX - point.x
        frame.origin.x = roomRight > frame.width + 60 ? point.x + 48 : point.x - 48 - frame.width
        frame.origin.x = min(max(frame.origin.x, visible.minX), visible.maxX - frame.width)
        if frame.insetBy(dx: -24, dy: -24).contains(point) { // no room sideways: go up or down instead
            frame.origin.x = panel.frame.origin.x
            frame.origin.y = point.y > visible.midY ? point.y - 48 - frame.height : point.y + 48
        }
        await NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.25
            panel.animator().setFrame(frame, display: true)
        }
    }

    /// Back to where you left it, once Genesis has finished.
    private func returnHome() {
        guard let home = homeFrame, let panel = NSApp.windows.first(where: { $0 is FloatingPanel }) else { return }
        homeFrame = nil
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.35
            panel.animator().setFrame(home, display: true)
        }
    }

    /// Where the floating sphere is, in global CoreGraphics coordinates: the pointer starts there.
    private func sphereCentre() -> CGPoint {
        let main = NSScreen.screens.first?.frame.height ?? 0
        if let panel = NSApp.windows.first(where: { $0 is FloatingPanel }) {
            let f = panel.frame
            return CGPoint(x: f.midX, y: main - (f.maxY - WidgetView.size / 2))
        }
        let m = NSEvent.mouseLocation
        return CGPoint(x: m.x, y: main - m.y)
    }

    // MARK: Voice enrolment (Settings)

    /// Start a clip of you reading: returns where it starts in the audio stream.
    func beginVoiceClip() async -> Double? {
        guard await Ear.requestAccess() else { micDenied(); return nil }
        do { try await ear.start() } catch { micError(error); return nil }
        return ear.now
    }

    /// The audio since `start`.
    func endVoiceClip(from start: Double) -> Data {
        let clip = ear.audio(from: start, to: ear.now)
        if !handsFree { ear.stop() }
        return clip
    }

    /// Settings revoked an "Always": make sure the engine's session forgets it too.
    func permissionsChanged() {
        send(["t": "permissionsChanged"])
    }

    /// Settings → You / About you changed: the engine rebuilds its instructions and keeps the conversation.
    func settingsChanged() {
        send(["t": "settingsChanged"])
    }

    /// Settings: say something with the current voice.
    func preview(_ text: String) {
        send(["t": "preview", "text": text])
    }

    /// The download fetched the natural voice: the engine starts it (it was speaking with the Mac's voice).
    func voiceDownloaded() {
        send(["t": "voiceInstalled"])
    }

    /// The Mac woke up: audio usually needs a fresh start after sleep.
    func didWake() {
        ear.log?("Mac woke up: restarting listening in 2 s")
        recoverListening(after: 2)
    }

    /// Start listening afresh (after sleep or an audio device change), unless you're mid-sentence with Genesis.
    private func recoverListening(after seconds: Double) {
        earRestart?.cancel()
        earRestart = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, handsFree else { return }
            if state == .listening {
                ear.log?("not restarting listening: you're mid-sentence (the watchdog will if the mic has stopped)")
                return
            }
            restartEar()
        }
    }

    // MARK: Cutting in without the name

    @ObservationIgnored private var cutInChecking = false
    /// The stretch being checked (its start, audio seconds), how many times, and up to where.
    @ObservationIgnored private var cutInCheck: (start: Double, checks: Int, upTo: Double) = (-1, 0, 0)
    /// Your voice varies from second to second (on real clips one 3 s window scored 0.32, the next 0.77), so a
    /// stretch gets a few looks as you keep talking; others never came near the threshold (0.18 at most).
    @ObservationIgnored private let cutInMaxChecks = 4

    /// Genesis is talking and someone said 3+ real words: if the voiceprint says it's you, stop and take it as the next
    /// request. Other people, the TV and anything unsure leave Genesis talking. Needs a voiceprint (Settings).
    private func considerCutIn(_ start: Double, _ end: Double, _ text: String) {
        guard voiceID.enrolled, !cutInChecking else { return }
        if cutInCheck.start != start { cutInCheck = (start, 0, 0) }
        // First look after 2 s of speech, then each further second, a few times at most.
        guard cutInCheck.checks < cutInMaxChecks, end >= cutInCheck.upTo + (cutInCheck.checks == 0 ? 0 : 1) else { return }
        // The last 3 s are the words just said (the stretch can begin well before, while Genesis talked).
        let pcm = ear.audio(from: max(start, end - 3), to: end)
        guard Double(pcm.count) >= 16_000 * 2 * 2.0 else { return } // not enough yet: the next result
        cutInChecking = true
        cutInCheck.checks += 1
        cutInCheck.upTo = end
        let attempt = cutInCheck.checks
        Task {
            let score = await voiceID.score(pcm, learn: false)
            cutInChecking = false
            let you = VoiceID.verdict(score) == true
            ear.log?(String(format: "cut-in check %d “%@”: voiceprint %.2f → %@", attempt, text, score ?? -1, you ? "you: stopping" : "not cutting in"))
            // (Genesis may have just finished meanwhile: what you said still becomes the request.)
            if you, state != .listening { ear.cutIn(at: start) }
        }
    }

    // MARK: Mic watchdog

    @ObservationIgnored private var micWatch: Task<Void, Never>?
    @ObservationIgnored private var lastBuffers = -1
    @ObservationIgnored private var silentChecks = 0
    @ObservationIgnored private var lastMicRescue = Date.distantPast

    /// Every 5 s: if listening is on but the mic has delivered nothing since the last two checks (10 s of awake time;
    /// hours of sleep don't count, only checks), start listening afresh. Covers a wake-up whose restart was skipped
    /// or didn't take, and any other stall. At most once every 30 s.
    func startMicWatchdog() {
        micWatch?.cancel()
        micWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self, !Task.isCancelled else { return }
                self.checkMic()
            }
        }
    }

    /// For testing cut-ins: Genesis's voice silent (0) or back (1); it still "speaks" (state, timing, deafness).
    func testVoiceVolume(_ v: Float) {
        ear.log?("test: Genesis's voice volume \(v)")
        voiceOut.volume = v
    }

    /// For testing the watchdog: stop the mic's audio reaching the ear without telling anything else.
    func testStallMic() {
        ear.log?("test: cutting the mic feed")
        ear.cutFeedForTest()
    }

    private func checkMic() {
        guard handsFree, ear.running else {
            silentChecks = 0
            lastBuffers = -1
            return
        }
        let heard = ear.buffersHeard
        silentChecks = heard == lastBuffers ? silentChecks + 1 : 0
        lastBuffers = heard
        guard silentChecks >= 2, Date().timeIntervalSince(lastMicRescue) > 30 else { return }
        ear.log?("mic delivered nothing for \(silentChecks * 5) s: restarting listening")
        lastMicRescue = Date()
        silentChecks = 0
        lastBuffers = -1
        if state == .listening { state = .idle } // that turn can't finish without the mic
        restartEar()
    }

    /// Settings changed how listening works (wake words, echo cancellation): start the ear afresh.
    func restartEar() {
        ear.stop()
        ear = makeEar()
        Task { await applyMicMode() }
    }

    /// Setup finished (or put off for later): start listening, and boot if the engine hasn't yet.
    func finishSetup() {
        setupPending = false
        Backdrop.mayAsk = true
        Task {
            // Listening starts only if the mic was allowed in setup: skipping it there means no prompt now either.
            let listening = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized ? await applyMicMode() : false
            guard !booted else { return }
            booted = true
            send(["t": "boot", "ear": listening])
        }
    }

    /// Setup's voice test: start listening now (the mic was just allowed), without the boot greeting.
    func listenForSetupTest() async -> Bool {
        await applyMicMode()
    }

    func newConversation() {
        send(["t": "reset"])
        resetCaption()
        reply = "Fresh conversation."
        showCaption()
        scheduleHide()
    }

    /// Dictation went in as heard although clean-up is on: a short note on screen (not while Genesis is busy talking).
    private func notCleaned(_ why: String) {
        guard state == .idle, approval == nil else { return }
        let reason: String
        switch why {
        case "too slow": reason = "Claude took too long"
        case "usage limit": reason = "you're at the Claude usage limit"
        default: reason = why
        }
        resetCaption()
        reply = "Typed in as heard, not cleaned up (\(reason)). Dictation → History can clean it up or fix it."
        showCaption()
        scheduleHide()
    }

    private func micDenied() {
        handsFreeChangedBy = "Genesis, because microphone access is off"
        handsFree = false
        errorText = "Microphone access is off. Turn it on in System Settings → Privacy & Security → Microphone."
        showCaption()
    }

    private func micError(_ error: Error) {
        errorText = "Couldn't open the microphone: \(error.localizedDescription)"
        showCaption()
    }

    // MARK: Caption

    private func resetCaption() {
        heard = ""
        reply = ""
        activity = ""
        errorText = nil
    }

    func showCaption() {
        hideTask?.cancel()
        captionVisible = true
    }

    func dismissCaption() {
        hideTask?.cancel()
        typing = false
        captionVisible = false
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled, approval == nil, !typing, state == .idle else { return }
            captionVisible = false
        }
    }
}
