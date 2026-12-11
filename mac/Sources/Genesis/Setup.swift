import AVFoundation
import ApplicationServices
import Speech
import EventKit
import SwiftUI

/// First-run setup: a blank Genesis becomes yours in a few steps. Every step can be skipped; where you got to is saved
/// (genesis.config.json → setup), so closing the window picks up there next time, and Settings → General can run it
/// again. Until it's finished (or put off), Genesis doesn't start the mic, ask for screen recording or greet you:
/// each permission is asked for here, with what it's for.
struct SetupView: View {
    let model: Genesis
    @Bindable var settings: GenesisSettings
    /// Close the window; `done` = finished (false = put off for later).
    let close: (_ done: Bool) -> Void

    enum Step: Int, CaseIterable {
        case welcome, checklist, you, voice, crew, finish
        var id: String { ["welcome", "checklist", "you", "voice", "crew", "finish"][rawValue] }
        var title: String {
            ["Welcome", "Get set up", "Your profile", "Voice", "Crew permissions", "All set"][rawValue]
        }
    }

    @State private var step: Step = .welcome

    var body: some View {
        VStack(spacing: 0) {
            // Where you are: a dot per step.
            HStack(spacing: 8) {
                ForEach(Step.allCases, id: \.self) { s in
                    Capsule().fill(s == step ? Color.white : s.rawValue < step.rawValue ? Color.white.opacity(0.45) : Color.white.opacity(0.12))
                        .frame(width: s == step ? 26 : 8, height: 8)
                        .accessibilityLabel("\(s.title)\(s == step ? ", current step" : "")")
                }
                Spacer()
                Text("Step \(step.rawValue + 1) of \(Step.allCases.count)").font(.system(size: 12)).foregroundStyle(Theme.faint)
            }
            .padding(.horizontal, 36).padding(.top, 30)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch step {
                    case .welcome: WelcomeStep(settings: settings)
                    case .checklist: ChecklistStep(model: model, settings: settings)
                    case .you: ProfileStep(model: model)
                    case .voice: VoiceStep(model: model, settings: settings)
                    case .crew: CrewStep(settings: settings)
                    case .finish: FinishStep(settings: settings)
                    }
                }
                .padding(.horizontal, 36).padding(.vertical, 26)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.never)

            HStack(spacing: 10) {
                if step != .welcome {
                    RoundButton(title: "Back", filled: false) { go(-1) }
                }
                Spacer()
                if step == .finish {
                    RoundButton(title: "Start \(settings.assistantName.isEmpty ? "Genesis" : settings.assistantName)", icon: "sparkles") { finish() }
                } else {
                    if step != .welcome {
                        Button("Skip") { skip() }.buttonStyle(.plain).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.muted)
                            .padding(.trailing, 6)
                    }
                    RoundButton(title: "Continue", icon: "arrow.right") { next() }
                }
            }
            .padding(.horizontal, 36).padding(.vertical, 22)
            .background(Theme.panel)
        }
        .frame(minWidth: 720, minHeight: 620)
        .background(Theme.bg)
        .preferredColorScheme(.dark)
        .font(.system(size: 14))
        .onAppear {
            settings.load()
            step = Step(rawValue: settings.setupStep) ?? .welcome
        }
    }

    private func next() {
        if step == .welcome { _ = settings.saveProfile(); model.settingsChanged() }
        settings.setupSkipped.removeAll { $0 == step.id }
        go(1)
    }

    private func skip() {
        if !settings.setupSkipped.contains(step.id) { settings.setupSkipped.append(step.id) }
        go(1)
    }

    private func go(_ d: Int) {
        guard let s = Step(rawValue: step.rawValue + d) else { return }
        withAnimation(.easeOut(duration: 0.18)) { step = s }
        settings.setupStep = s.rawValue
        settings.saveSetup()
    }

    private func finish() {
        settings.setupDone = true
        settings.setupStep = 0
        settings.saveSetup()
        close(true)
    }
}

// MARK: - Bits

private func heading(_ title: String, _ note: String) -> some View {
    VStack(alignment: .leading, spacing: 8) {
        Text(title).font(.system(size: 30, weight: .semibold)).tracking(-0.5)
        Text(note).font(.system(size: 14.5)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
    }
}

private func input(_ placeholder: String, text: Binding<String>) -> some View {
    TextField(placeholder, text: text)
        .textFieldStyle(.plain).padding(11)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
}

private struct Row<Trailing: View>: View {
    let icon: String
    let title: String
    let note: String
    @ViewBuilder let trailing: () -> Trailing
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.system(size: 17)).frame(width: 34, height: 34)
                .background(.white.opacity(0.07), in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 15, weight: .semibold))
                Text(note).font(.system(size: 12.5)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            trailing()
        }
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

private struct Badge: View {
    let ok: Bool
    let text: String
    var body: some View {
        Label(text, systemImage: ok ? "checkmark.circle.fill" : "circle.dashed")
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(ok ? .green : Theme.muted)
    }
}

// MARK: - 1. Welcome

private struct WelcomeStep: View {
    @Bindable var settings: GenesisSettings
    var body: some View {
        heading("Welcome to Genesis", "Your assistant on this Mac. Say its name and talk; it answers in a natural voice, sees your screen, keeps your day in order, and has a crew of helpers. A few steps, and it's yours. You can skip any of them.")
        VStack(alignment: .leading, spacing: 8) {
            Text("What should it call you?").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted)
            input("Your name", text: $settings.owner).accessibilityLabel("Your name")
        }
        VStack(alignment: .leading, spacing: 8) {
            Text("And what will you call it?").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted)
            input("Genesis", text: $settings.assistantName).accessibilityLabel("Its name")
            Text("It listens for this name. You can change it, your time zone and your currency later in Settings.")
                .font(.system(size: 12)).foregroundStyle(Theme.faint)
        }
    }
}

// MARK: - 2. Get set up: everything Genesis needs, as a checklist

/// How Genesis thinks with Claude: whoever is signed in to Claude's own tool (`claude auth status`, asked of the one that
/// comes with the Agent SDK, in the same settings folder the engine uses). The download: a Claude Console sign-in made
/// in setup (ClaudeLogin); a claude.ai subscription sign-in doesn't count there. From source: the developer's own.
enum ClaudeSignIn: Equatable {
    case checking
    case notInstalled
    case signedOut
    case signedIn(String) // how: "your Claude Console account (name@…)", "your Claude account (name@…)"

    var ok: Bool { if case .signedIn = self { true } else { false } }

    static func check() async -> ClaudeSignIn {
        await Task.detached {
            let p = Process()
            if let sdk = Locations.sdkClaude {
                p.executableURL = sdk
                p.arguments = ["auth", "status", "--json"]
            } else {
                p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                p.arguments = ["claude", "auth", "status", "--json"]
            }
            p.environment = Locations.claudeEnvironment()
            let out = Pipe()
            p.standardOutput = out
            p.standardError = Pipe()
            do { try p.run() } catch { return .notInstalled }
            p.waitUntilExit()
            if p.terminationStatus == 127 { return .notInstalled }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            guard let json, json["loggedIn"] as? Bool == true else { return .signedOut }
            let method = json["authMethod"] as? String ?? ""
            if Locations.packaged, method == "claude.ai" { return .signedOut } // the download thinks with a Console sign-in only
            let email = json["email"] as? String
            let how = method == "claude.ai" ? "your Claude account" : Locations.packaged ? "your Claude Console account" : "your Claude sign-in"
            return .signedIn(email.map { "\(how) (\($0))" } ?? how)
        }.value
    }
}

/// One line of the checklist: icon, what it is, where it's at, and its button (or a check mark when it's done).
private struct Item<Action: View>: View {
    let icon: String
    let title: String
    let note: String
    var done = false
    var optional = false
    var progress: Double? = nil
    @ViewBuilder let action: () -> Action

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: done ? "checkmark.circle.fill" : icon).font(.system(size: 17))
                    .foregroundStyle(done ? Color.green : Theme.text)
                    .frame(width: 34, height: 34).background(.white.opacity(done ? 0 : 0.07), in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(title).font(.system(size: 15, weight: .semibold))
                        if optional { Text("Optional").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.faint) }
                    }
                    Text(note).font(.system(size: 12.5)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                action()
            }
            if let progress {
                ProgressView(value: progress).progressViewStyle(.linear).tint(.white)
                    .accessibilityLabel("\(title) \(Int(progress * 100)) percent")
            }
        }
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .contain)
    }
}

private func phaseNote(_ phase: VoiceDownload.Phase, idle: String, done: String) -> String {
    switch phase {
    case .idle: idle
    case .running(let stage, let f): "\(stage)… \(Int(f * 100))%"
    case .failed(let why): why
    case .done: done
    }
}

private func phaseProgress(_ phase: VoiceDownload.Phase) -> Double? {
    if case .running(_, let f) = phase { return f }
    return nil
}

@ViewBuilder
private func phaseButton(_ phase: VoiceDownload.Phase, _ title: String, start: @escaping () -> Void) -> some View {
    switch phase {
    case .idle: RoundButton(title: title) { start() }
    case .failed: RoundButton(title: "Try again") { start() }
    case .running: ProgressView().controlSize(.small)
    case .done: Badge(ok: true, text: "Done")
    }
}

private struct ChecklistStep: View {
    let model: Genesis
    @Bindable var settings: GenesisSettings
    var voice = VoiceDownload.shared
    var tasks = SetupTasks.shared
    @State private var claude: ClaudeSignIn = .checking
    var login = ClaudeLogin.shared
    @State private var code = ""
    @State private var states: [String: Permission.State] = [:]
    @State private var everything = false

    var body: some View {
        heading("Get set up", "Everything Genesis needs, in one place. Press Set up everything to start the downloads and the permission questions at once, or go one at a time. You can leave this and come back: Settings → General → Run setup again.")
        HStack(spacing: 12) {
            RoundButton(title: everything ? "Setting up…" : "Set up everything", icon: "sparkles") { setUpEverything() }
                .disabled(everything)
            Text("\(doneCount) of \(totalCount) done").font(.system(size: 13)).foregroundStyle(Theme.muted)
        }

        section("Genesis")
        Item(icon: "gearshape.2", title: "Genesis's engine", note: model.state == .offline ? "Starting…" : "Comes with the app, nothing to download.",
             done: model.state != .offline) { if model.state == .offline { ProgressView().controlSize(.small) } }
        claudeItem
        Item(icon: "waveform", title: "Natural voice",
             note: Locations.packaged ? phaseNote(voice.phase, idle: "About 1.7 GB. Until it's here, Genesis speaks with the Mac's own voice.", done: "Ready.") : "Set up from source (tts/.venv).",
             done: !Locations.packaged || voice.phase == .done || !voice.needed, progress: phaseProgress(voice.phase)) {
            if Locations.packaged && voice.needed { phaseButton(voice.phase, "Download") { voice.start { model.voiceDownloaded() } } }
        }
        Item(icon: "text.bubble", title: "Speech to text",
             note: phaseNote(tasks.speech, idle: "Apple's on-device model, so it can hear you. Nothing you say leaves the Mac.", done: "Ready, on this Mac."),
             done: tasks.speech == .done, progress: phaseProgress(tasks.speech)) {
            phaseButton(tasks.speech, "Get it") { tasks.startSpeech() }
        }
        Item(icon: "bubble.left.and.text.bubble.right", title: "Voice notes from your phone",
             note: phaseNote(tasks.whisper, idle: "A 190 MB speech model (Whisper), for voice notes you send on Telegram.", done: "Ready."),
             done: tasks.whisper == .done, optional: true, progress: phaseProgress(tasks.whisper)) {
            phaseButton(tasks.whisper, "Download") { tasks.startWhisper() }
        }

        section("Permissions")
        ForEach(Permission.all) { p in
            let state = states[p.id] ?? .notAsked
            Item(icon: p.icon, title: p.title, note: p.note, done: state == .granted) {
                switch state {
                case .granted: Badge(ok: true, text: "Allowed")
                case .denied: RoundButton(title: "Open System Settings", filled: false) { p.openSettings() }
                case .notAsked: RoundButton(title: "Allow") { p.request() }
                }
            }
        }
        Text("Switched on in System Settings? It shows here within a second. Screen recording may need Genesis to be quit and opened again.")
            .font(.system(size: 12)).foregroundStyle(Theme.faint)

        section("Optional")
        PhonePairing(settings: settings)
        Item(icon: "globe", title: "Web browser for the crew",
             note: phaseNote(tasks.browser, idle: "About 90 MB. Crew members browse in a browser of their own, never yours. Otherwise it downloads the first time one needs it.", done: "Ready."),
             done: tasks.browser == .done, optional: true, progress: phaseProgress(tasks.browser)) {
            phaseButton(tasks.browser, "Download") { tasks.startBrowser() }
        }
        Text("Gmail and Google Calendar come in a later test build.").font(.system(size: 12)).foregroundStyle(Theme.faint)
            .onChange(of: login.state) { _, state in
                guard state == .done else { return }
                Task {
                    claude = await ClaudeSignIn.check()
                    if claude.ok { model.restartEngine() } else { login.state = .failed("Signed in, but not with a Claude Console account. Try again with one.") }
                }
            }
            .task {
                claude = await ClaudeSignIn.check()
                await tasks.refresh()
                if Locations.packaged, !voice.needed { voice.phase = .done }
                // Live: picks up permissions switched on in System Settings, and downloads finishing.
                while !Task.isCancelled {
                    states = Dictionary(uniqueKeysWithValues: Permission.all.map { ($0.id, $0.state) })
                    try? await Task.sleep(for: .seconds(1))
                }
            }
    }

    @ViewBuilder private var claudeItem: some View {
        switch claude {
        case .signedIn(let how):
            Item(icon: "sparkles", title: "Claude", note: "Signed in with \(how).", done: true) { EmptyView() }
        case .checking:
            Item(icon: "sparkles", title: "Claude", note: "Checking…") { ProgressView().controlSize(.small) }
        case .notInstalled, .signedOut:
            if Locations.packaged { signIn } else {
                Item(icon: "sparkles", title: "Claude", note: "This developer build uses the Claude sign-in on this Mac: run `claude` in Terminal and log in, then check again.") {
                    RoundButton(title: "Check again") { Task { claude = await ClaudeSignIn.check() } }
                }
            }
        }
    }

    /// The download's Claude row before signing in: one button, the browser does the rest.
    @ViewBuilder private var signIn: some View {
        switch login.state {
        case .waiting:
            Item(icon: "sparkles", title: "Claude", note: "Finish signing in in your browser, then come back here.") {
                HStack(spacing: 12) {
                    ProgressView().controlSize(.small)
                    Button("Cancel") { login.cancel() }
                        .buttonStyle(.plain).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.muted)
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                if let page = login.page {
                    Button("Browser didn't open? Open the sign-in page") { NSWorkspace.shared.open(page) }
                        .buttonStyle(.plain).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.muted)
                }
                Text("If the page shows a code instead of sending you back, paste it here:").font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                HStack(spacing: 10) {
                    TextField("Code", text: $code).textFieldStyle(.plain).padding(11)
                        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .onSubmit { login.send(code: code); code = "" }
                    RoundButton(title: "Send", filled: false) { login.send(code: code); code = "" }
                }
            }
            .padding(16)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        case .failed(let why):
            Item(icon: "sparkles", title: "Claude", note: why) {
                RoundButton(title: "Try again") { login.start() }
            }
        case .idle, .done:
            Item(icon: "sparkles", title: "Claude", note: "Genesis thinks with Claude. Sign in with your Claude Console account (add some credit there first): usage is billed to it.") {
                RoundButton(title: "Sign in with Claude") { login.start() }
            }
        }
    }

    private func section(_ title: String) -> some View {
        Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted).padding(.top, 6)
    }

    private var doneFlags: [Bool] {
        [model.state != .offline, claude.ok, !Locations.packaged || !voice.needed || voice.phase == .done, tasks.speech == .done]
            + Permission.all.map { states[$0.id] == .granted }
    }
    private var doneCount: Int { doneFlags.filter { $0 }.count }
    private var totalCount: Int { doneFlags.count }

    /// Start every download, then ask for the permissions one after another (macOS shows one question at a time).
    private func setUpEverything() {
        everything = true
        if Locations.packaged, voice.needed { voice.start { model.voiceDownloaded() } }
        tasks.startSpeech()
        tasks.startWhisper()
        tasks.startBrowser()
        Task {
            for p in Permission.all where p.state == .notAsked {
                p.request()
                // Wait for the answer (or, for the two that open System Settings, a moment) before the next question.
                for _ in 0..<(p.id == "mic" || p.id == "speech" ? 120 : 4) {
                    try? await Task.sleep(for: .seconds(0.5))
                    if p.state != .notAsked { break }
                }
            }
            if !claude.ok, Locations.packaged { login.start() } // last: the browser opens on the Claude sign-in
            everything = false
        }
    }
}

/// Telegram pairing (setup and its checklist): a bot token, then /pair with the code.
private struct PhonePairing: View {
    @Bindable var settings: GenesisSettings
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Image(systemName: settings.pairedWith.isEmpty ? "iphone" : "checkmark.circle.fill").font(.system(size: 17))
                    .foregroundStyle(settings.pairedWith.isEmpty ? Theme.text : Color.green)
                    .frame(width: 34, height: 34).background(.white.opacity(settings.pairedWith.isEmpty ? 0.07 : 0), in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("Your phone").font(.system(size: 15, weight: .semibold))
                        Text("Optional").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.faint)
                    }
                    Text("Talk to Genesis from Telegram when you're away: reminders, approvals and crew news come to your phone.")
                        .font(.system(size: 12.5)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
            if !settings.pairedWith.isEmpty {
                Badge(ok: true, text: "Paired with \(settings.pairedWith)\(settings.botName.isEmpty ? "" : " via @\(settings.botName)")")
            } else if !settings.pairCode.isEmpty {
                Text("Now open **@\(settings.botName)** in Telegram and send: `/pair \(settings.pairCode)`")
                Text("This updates once it's paired.").font(.system(size: 12)).foregroundStyle(Theme.muted)
            } else {
                Text("1. In Telegram, message **@BotFather**, send `/newbot`, and pick a name.\n2. Paste the token it gives you here.")
                    .font(.system(size: 13)).foregroundStyle(Theme.muted)
                HStack(spacing: 10) {
                    SecureField("Bot token", text: $settings.telegramToken)
                        .textFieldStyle(.plain).padding(11)
                        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .onSubmit { Task { await settings.saveTelegram() } }
                    RoundButton(title: "Connect") { Task { await settings.saveTelegram() } }
                }
            }
            if !settings.telegramNote.isEmpty { Text(settings.telegramNote).font(.system(size: 12)).foregroundStyle(Theme.muted) }
        }
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                if settings.pairedWith.isEmpty && !settings.pairCode.isEmpty { settings.loadTelegram() }
            }
        }
    }
}

// MARK: - 3. Permissions

/// A macOS permission: what it's for, whether it's given (checked live), and how to give it.
struct Permission: Identifiable {
    enum State { case granted, denied, notAsked }
    let id: String
    let icon: String
    let title: String
    let note: String
    let pane: String // System Settings → Privacy & Security → this

    static let all: [Permission] = [
        Permission(id: "mic", icon: "mic", title: "Microphone",
                   note: "To hear its name and what you say. What it hears stays on this Mac.", pane: "Privacy_Microphone"),
        Permission(id: "speech", icon: "waveform", title: "Speech Recognition",
                   note: "To turn what you say into words, on this Mac.", pane: "Privacy_SpeechRecognition"),
        Permission(id: "screen", icon: "rectangle.dashed", title: "Screen & System Audio Recording",
                   note: "To look at your screen when you ask, and to let its dots match what's behind them.", pane: "Privacy_ScreenCapture"),
        Permission(id: "accessibility", icon: "hand.point.up.left", title: "Accessibility",
                   note: "To click and type for you when you ask it to use an app.", pane: "Privacy_Accessibility"),
        Permission(id: "calendar", icon: "calendar", title: "Calendars",
                   note: "So the Genesis bar (⌥⇧Space) can show what's next and add events you type.", pane: "Privacy_Calendars"),
    ]

    @MainActor var state: State {
        switch id {
        case "mic":
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: return .granted
            case .notDetermined: return .notAsked
            default: return .denied
            }
        case "speech":
            switch SFSpeechRecognizer.authorizationStatus() {
            case .authorized: return .granted
            case .notDetermined: return .notAsked
            default: return .denied
            }
        case "calendar":
            switch EKEventStore.authorizationStatus(for: .event) {
            case .fullAccess: return .granted
            case .notDetermined: return .notAsked
            default: return .denied
            }
        case "screen":
            // macOS doesn't say "denied" for this one: once asked, it's off until switched on in System Settings.
            return CGPreflightScreenCaptureAccess() ? .granted : UserDefaults.standard.bool(forKey: "askedScreen") ? .denied : .notAsked
        default:
            return AXIsProcessTrusted() ? .granted : UserDefaults.standard.bool(forKey: "askedAccessibility") ? .denied : .notAsked
        }
    }

    /// Ask macOS (the system prompt), or open System Settings when it's already been refused.
    @MainActor func request() {
        if state == .denied { return openSettings() }
        switch id {
        case "mic": AVCaptureDevice.requestAccess(for: .audio) { _ in }
        case "speech": SFSpeechRecognizer.requestAuthorization { _ in }
        case "calendar": Task { _ = try? await EKEventStore().requestFullAccessToEvents() }
        case "screen":
            UserDefaults.standard.set(true, forKey: "askedScreen")
            CGRequestScreenCaptureAccess()
        default:
            UserDefaults.standard.set(true, forKey: "askedAccessibility")
            _ = Hands.allowed(prompt: true)
        }
    }

    func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }
}

// MARK: - 4. Voice

private struct VoiceStep: View {
    let model: Genesis
    @Bindable var settings: GenesisSettings
    @State private var testing = false
    @State private var heard = false
    @State private var testNote = ""

    private static let picks = ["bf_emma", "af_heart", "am_michael", "bm_george"]

    var body: some View {
        heading("Voice", "Pick how it sounds, teach it your voice if you like, and say its name to try it.")
        VStack(alignment: .leading, spacing: 10) {
            Text("Its voice").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted)
            HStack(spacing: 10) {
                ForEach(GenesisSettings.voices.filter { Self.picks.contains($0.id) }) { v in
                    Button {
                        settings.voice = v.id
                        settings.saveVoice()
                        model.preview("Hi\(settings.owner.isEmpty ? "" : " \(settings.owner)"). This is how I sound.")
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(v.name).font(.system(size: 14, weight: .semibold))
                            Text("\(v.accent) \(v.gender)").font(.system(size: 11.5)).foregroundStyle(Theme.muted)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .background(settings.voice == v.id ? Color.white.opacity(0.16) : Color.white.opacity(0.05),
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Voice \(v.name)")
                }
            }
            Text("Click one to hear it. More voices in Settings.").font(.system(size: 12)).foregroundStyle(Theme.faint)
        }

        VoiceEnrolment(model: model, voiceID: model.voiceID)

        Row(icon: "waveform.badge.mic", title: "Say “\(settings.assistantName.isEmpty ? "Genesis" : settings.assistantName), hello”",
            note: heard ? "Heard you. It listens for its name all day; turn that off any time in the menu bar." : testNote.isEmpty ? "Checks that it hears its name through your microphone." : testNote) {
            if heard {
                Badge(ok: true, text: "Works")
            } else if testing {
                ProgressView().controlSize(.small)
            } else {
                RoundButton(title: "Try it") { test() }
            }
        }
        .onChange(of: model.state) { if testing, [.listening, .transcribing, .thinking].contains(model.state) { heard = true; testing = false } }
    }

    private func test() {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            testNote = "Allow the microphone first (Get set up, the step before)."
            return
        }
        testing = true
        Task {
            if !(await model.listenForSetupTest()) {
                testing = false
                testNote = "It couldn't start listening. Check the microphone in System Settings."
            }
        }
    }
}

// MARK: - 6. Crew permissions

/// Links in, and Genesis researches the owner into a Wikipedia-style profile for the Career page (career/bio.ts).
private struct ProfileStep: View {
    let model: Genesis
    @State private var links: [String: String] = [:]
    @State private var other = ""
    @State private var started = false

    private static let kinds: [(String, String)] = [("LinkedIn", "linkedin.com/in/you"), ("X", "x.com/you"), ("GitHub", "github.com/you"), ("Portfolio", "yoursite.com")]

    private var given: [[String: String]] {
        var out = Self.kinds.compactMap { k -> [String: String]? in
            let v = (links[k.0] ?? "").trimmingCharacters(in: .whitespaces)
            return v.isEmpty ? nil : ["label": k.0, "url": v]
        }
        for line in other.split(whereSeparator: { $0 == "\n" || $0 == "," || $0 == " " }) where line.contains(".") {
            out.append(["label": "", "url": String(line)])
        }
        return out
    }

    var body: some View {
        heading("Your profile", "Paste your links and Genesis researches you on the public web, then writes a Wikipedia-style profile of your career on the Career page. It uses it to understand your work and, once you've checked it, to tailor your CVs. Public pages only; nothing private.")
        VStack(spacing: 10) {
            ForEach(Self.kinds, id: \.0) { k in
                HStack(spacing: 12) {
                    Text(k.0).font(.system(size: 13, weight: .medium)).frame(width: 80, alignment: .leading)
                    input(k.1, text: Binding(get: { links[k.0] ?? "" }, set: { links[k.0] = $0 }))
                }
            }
            HStack(alignment: .top, spacing: 12) {
                Text("Others").font(.system(size: 13, weight: .medium)).frame(width: 80, alignment: .leading).padding(.top, 11)
                input("Dribbble, Behance, Medium, a talk… (one per line)", text: $other)
            }
        }
        HStack(spacing: 12) {
            if started {
                Badge(ok: true, text: "Researching")
                Text("It takes a few minutes. Carry on; read it later on Career › Profile.").font(.system(size: 13)).foregroundStyle(Theme.muted)
            } else {
                RoundButton(title: "Research me", icon: "sparkle.magnifyingglass") {
                    model.careerBio("build", ["links": given])
                    started = true
                }
                .disabled(given.isEmpty).opacity(given.isEmpty ? 0.5 : 1)
                Text("Your links are also used when the crew fills in job applications.").font(.system(size: 12.5)).foregroundStyle(Theme.faint)
            }
        }
        .padding(.top, 4)
    }
}

private struct CrewStep: View {
    @Bindable var settings: GenesisSettings
    var body: some View {
        heading("Crew permissions", "Your crew are AI helpers that work in the background. Choose what they may do on their own; the rest waits for your yes. Deleting and paying always ask.")
        VStack(spacing: 10) {
            ForEach(GenesisSettings.crewActions) { action in
                HStack(spacing: 12) {
                    Image(systemName: action.icon).foregroundStyle(Theme.muted).frame(width: 18)
                    Text(action.label)
                    Spacer()
                    if action.locked {
                        Label("Always asks", systemImage: "lock.fill").font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.muted)
                    } else {
                        Picker(action.label, selection: Binding(
                            get: { settings.crewPolicy[action.id] ?? "ask" },
                            set: { settings.crewPolicy[action.id] = $0; settings.saveCrew() })) {
                            ForEach(GenesisSettings.verdicts, id: \.id) { Text($0.label).tag($0.id) }
                        }
                        .pickerStyle(.segmented).labelsHidden().frame(width: 290)
                    }
                }
            }
        }
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        Text("Crew members work in \(settings.projectsFolder). Change any of this later in Settings.")
            .font(.system(size: 12)).foregroundStyle(Theme.faint)
    }
}

// MARK: - 7. All set

private struct FinishStep: View {
    @Bindable var settings: GenesisSettings
    @State private var claude: ClaudeSignIn = .checking
    @State private var allowed: [String] = []

    var body: some View {
        heading("All set\(settings.owner.isEmpty ? "" : ", \(settings.owner)")", "Say “\(settings.assistantName.isEmpty ? "Genesis" : settings.assistantName)” and talk, press ⌥Space, or click its dots. \(BarPrefs.shared.label) opens the Genesis bar, to type instead. The dashboard is in the menu bar.")
        VStack(alignment: .leading, spacing: 10) {
            line(!settings.owner.isEmpty, settings.owner.isEmpty ? "No name yet (Settings → You)" : "Calls you \(settings.owner)")
            line(claude.ok, claudeText)
            line(allowed.count == Permission.all.count, "\(allowed.count) of \(Permission.all.count) permissions allowed\(allowed.count < Permission.all.count ? " (Settings or this setup again for the rest)" : "")")
            line(!settings.pairedWith.isEmpty, settings.pairedWith.isEmpty ? "Phone not paired (Settings → Phone)" : "Phone paired")
            if !settings.setupSkipped.isEmpty {
                Text("Skipped: \(settings.setupSkipped.compactMap { id in SetupView.Step.allCases.first { $0.id == id }?.title }.joined(separator: ", ")). Settings → General → Run setup again.")
                    .font(.system(size: 12)).foregroundStyle(Theme.faint)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .task {
            allowed = Permission.all.filter { $0.state == .granted }.map(\.id)
            claude = await ClaudeSignIn.check()
        }
    }

    private var claudeText: String {
        switch claude {
        case .checking: "Checking Claude…"
        case .signedIn: "Connected to Claude"
        default: "Claude not connected yet: Genesis can't think until it is"
        }
    }

    private func line(_ ok: Bool, _ text: String) -> some View {
        Label(text, systemImage: ok ? "checkmark.circle.fill" : "exclamationmark.circle")
            .foregroundStyle(ok ? Theme.text : .orange).font(.system(size: 13.5))
    }
}
