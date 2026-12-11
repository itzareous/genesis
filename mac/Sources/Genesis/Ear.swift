import AVFoundation
import Foundation
import Speech

/// Genesis's ears: one always-on, on-device Apple speech session (SpeechAnalyzer).
///
/// - Everything heard becomes a finished `Segment` (for the day log), addressed to Genesis or not.
/// - The wake word is spotted in *live partial* text, so Genesis reacts while you're still talking.
/// - End of turn is decided from the words as well as the silence: a finished question ends fast,
///   a trailing "and…" or "um" waits longer.
/// - While Genesis is speaking, what the mic hears is its own voice, so those results are dropped.
@MainActor
final class Ear {
    struct Segment {
        let start: Date
        let end: Date
        let text: String
        let addressed: Bool
        /// Position in the audio stream (seconds), to fetch the sentence's audio with `audio(from:to:)`.
        let audioStart: Double
        let audioEnd: Double
    }

    /// dictation: hold Control and talk; the words go where you're typing, not to Genesis.
    /// cutIn: you talked over Genesis without its name (3+ words, your voice): what you say is the next request.
    /// mention: a wake-word turn whose name came mid-sentence ("…resume Genesis please"), only ever passed to
    /// `onCommand`: the whole sentence is the request, and it may have been said about Genesis rather than to it.
    enum Trigger { case wake, followUp, pushToTalk, dictation, mention, cutIn }

    var onLevel: ((Float) -> Void)?
    var onSpeech: ((Bool) -> Void)?
    /// Genesis is being addressed (wake word heard, follow-up reply started, or push-to-talk).
    var onAttention: ((Trigger) -> Void)?
    /// The command so far, live, without the wake word.
    var onPartial: ((String) -> Void)?
    /// End of turn. Empty text means just the name was said.
    var onCommand: ((String, Trigger) -> Void)?
    var onSegment: ((Segment) -> Void)?
    var onFailure: ((String) -> Void)?
    /// The audio hardware changed under us (headphones, a different mic): the engine needs a fresh start.
    var onRouteChange: (() -> Void)?
    private var routeObserver: NSObjectProtocol?
    /// Diagnostics (data/ear.log).
    var log: ((String) -> Void)?

    /// Genesis is talking: drop what the mic hears.
    var deaf = false { didSet { if deaf != oldValue { markDeaf(deaf) } } }
    /// Until then, the next thing said is taken as a reply without the wake word.
    var followUpUntil = Date.distantPast
    /// What Genesis is saying right now: its own name in there must not count as you interrupting.
    var speakingText = ""
    /// You said the wake word over Genesis's voice.
    var onBargeIn: (() -> Void)?
    /// Genesis is talking and someone said 3+ real words (not its own sentence): the app checks the voiceprint on
    /// this stretch (audio seconds) and calls `cutIn(at:)` if it's you.
    var onCutInCandidate: ((_ start: Double, _ end: Double, _ text: String) -> Void)?
    private var bargedIn = false // until this turn ends, Genesis's lingering voice doesn't deafen the mic
    /// The running audio engine (voice processing on), for playing Genesis's voice so the mic can cancel it.
    /// Without echo cancellation there's nothing to gain, and attaching the voice player to the running mic engine
    /// stalled both (the mic and the voice stopped): the voice then uses its own engine.
    var engine: AVAudioEngine? { running && echoCancellation ? audio : nil }

    private(set) var running = false
    /// Audio buffers the mic has delivered since the ear started: the watchdog checks this keeps rising.
    private(set) var buffersHeard = 0
    var attending: Bool { trigger != nil }

    private let locale: String
    private let vocabulary: [String]
    private let wake: NSRegularExpression
    /// The wake words, lower case, to find the name among recognised words.
    private let names: Set<String>
    /// In this turn, the words before the name ran straight into it ("…resume Genesis please").
    private var nameInSameBreath = false

    private let audio = AVAudioEngine()
    private var analyzer: SpeechAnalyzer?
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var resultsTask: Task<Void, Never>?
    private var ticker: Timer?
    private let clock = AudioClock()
    private let recent = SampleRing(seconds: 60) // the last minute of what the recogniser heard
    private var startWall = Date()

    // Level-based voice activity, for end-of-turn and the "hearing" glow.
    private var noiseFloor: Float = -55
    private var lastLoud = Date.distantPast
    private var speaking = false
    private var levelStats: (count: Int, peak: Float, at: Date) = (0, -100, Date())

    // The turn being addressed to Genesis.
    private var trigger: Trigger?
    private var attendStart: Double = 0 // audio seconds
    private var attendWall = Date()
    private var finals: [String] = []
    private var volatile = ""
    private var finishing = false
    /// Audio span of the last finished turn: late results inside it neither re-trigger nor count as ambient.
    private var lastTurn: (start: Double, end: Double) = (0, 0)

    // Audio-time intervals when Genesis was talking.
    private var deafIntervals: [ListeningRules.Span] = []
    /// When someone started speaking (audio seconds), while Genesis wasn't: tells a reply apart from Genesis's voice.
    private var onsets: [Double] = []
    private var deafSince: Double?

    private let echoCancellation: Bool

    /// Lower other apps' audio (music, videos) while Genesis listens or talks, with a short fade, and put it back.
    /// Done by the mic's voice processing: it never lowers Genesis's own sounds (its voice, chimes), changes take
    /// effect while running, and the system restores the audio by itself if the mic stops or Genesis quits or crashes.
    /// Needs echo cancellation on (voice.echoCancellation); without it this does nothing.
    var duckOthers = false {
        didSet {
            guard duckOthers != oldValue, running, echoCancellation else { return }
            audio.inputNode.voiceProcessingOtherAudioDuckingConfiguration = Ear.ducking(duckOthers)
        }
    }

    /// Measured on this Mac (system audio captured, a tone from another app): .min leaves it as it is,
    /// .mid takes it down 16 dB (to about 16%), .default 22 dB (about 8%, the one used), .max 42 dB (almost silent).
    /// About 0.5 s to fade down, 0.3 s back up.
    private static func ducking(_ on: Bool) -> AVAudioVoiceProcessingOtherAudioDuckingConfiguration {
        .init(enableAdvancedDucking: false, duckingLevel: on ? .default : .min)
    }

    init(locale: String, wakeWords: [String], vocabulary: [String], echoCancellation: Bool = true) {
        self.echoCancellation = echoCancellation
        self.locale = locale
        self.vocabulary = vocabulary
        let pattern = wakeWords.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        wake = try! NSRegularExpression(pattern: "\\b(?:hey|ok|okay|yo)?[\\s,]*(?:\(pattern))\\b[\\s,.!?]*", options: .caseInsensitive)
        names = Set(wakeWords.map { $0.lowercased().filter(\.isLetter) })
    }

    // MARK: Lifecycle

    private var starting = false

    func start() async throws {
        guard !running, !starting else { return }
        starting = true
        defer { starting = false }
        let wanted = Locale(identifier: locale)
        let loc = await SpeechTranscriber.supportedLocale(equivalentTo: wanted) ?? Locale(identifier: "en_US")
        let transcriber = SpeechTranscriber(locale: loc, transcriptionOptions: [],
                                            reportingOptions: [.volatileResults, .fastResults],
                                            attributeOptions: [.audioTimeRange])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let context = AnalysisContext()
        context.contextualStrings[.general] = vocabulary
        try await analyzer.setContext(context)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw EarError("No audio format for on-device speech")
        }
        let (stream, input) = AsyncStream<AnalyzerInput>.makeStream()
        try await analyzer.start(inputSequence: stream)

        let node = audio.inputNode
        // Apple's voice processing: echo cancellation against what this engine plays (Genesis's voice),
        // so you can talk over it. Its ducking of other apps' audio stays off (this mic is on all day) except while
        // Genesis is listening or talking (`duckOthers`).
        do {
            try node.setVoiceProcessingEnabled(echoCancellation)
            if echoCancellation {
                node.voiceProcessingOtherAudioDuckingConfiguration = Ear.ducking(duckOthers)
            }
        } catch {
            log?("voice processing unavailable: \(error.localizedDescription)")
        }
        let inFormat = node.outputFormat(forBus: 0)
        guard let converter = AVAudioConverter(from: inFormat, to: format) else {
            throw EarError("Unsupported microphone format")
        }
        // With voice processing the input has several channels; the first is the cleaned-up (echo-cancelled) mic.
        if inFormat.channelCount > 1 { converter.channelMap = [0] }
        clock.reset(sampleRate: format.sampleRate)
        recent.reset(sampleRate: format.sampleRate)
        let clock = self.clock
        let recent = self.recent
        node.installTap(onBus: 0, bufferSize: 2048, format: inFormat) { [weak self] buffer, _ in
            let db = Ear.decibels(buffer)
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * format.sampleRate / inFormat.sampleRate) + 64
            guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
            var fed = false
            var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true
                status.pointee = .haveData
                return buffer
            }
            guard error == nil, out.frameLength > 0 else { return }
            // Exact sample counts, not seconds: rounding made chunks appear to overlap, which the recogniser rejects.
            let at = clock.advance(frames: Int64(out.frameLength))
            if let samples = out.int16ChannelData?[0] {
                recent.append(UnsafeBufferPointer(start: samples, count: Int(out.frameLength)), at: at.value)
            }
            input.yield(AnalyzerInput(buffer: out, bufferStartTime: at))
            Task { @MainActor in self?.level(db) }
        }
        audio.prepare()
        try audio.start()
        startWall = Date()
        routeObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: audio, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, Date().timeIntervalSince(self.startWall) > 4 else { return } // our own start-up settling
                self.log?("audio configuration changed: restarting")
                self.onRouteChange?()
            }
        }
        log?(String(format: "listening (%@, mic %@ → %@)", loc.identifier, inFormat.description, format.description))

        self.analyzer = analyzer
        self.input = input
        running = true
        resultsTask = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    self?.handle(result)
                }
            } catch {
                self?.onFailure?("Listening stopped: \(error.localizedDescription)")
            }
        }
        ticker = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    /// Testing only: the mic's buffers stop arriving (as in a stall) while the ear still thinks it's running.
    func cutFeedForTest() {
        audio.inputNode.removeTap(onBus: 0)
    }

    func stop() {
        guard running else { return }
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
        routeObserver = nil
        ticker?.invalidate()
        audio.inputNode.removeTap(onBus: 0)
        audio.stop()
        input?.finish()
        resultsTask?.cancel()
        let analyzer = self.analyzer
        Task { await analyzer?.cancelAndFinishNow() }
        self.analyzer = nil
        running = false
        trigger = nil
        onLevel?(0)
        onSpeech?(false)
    }

    /// The audio heard between two stream positions (seconds), as 16 kHz mono 16-bit PCM; empty if it's no longer kept.
    func audio(from start: Double, to end: Double) -> Data {
        recent.slice(from: start, to: end)
    }

    /// Where the last finished turn sits in the audio stream (for checking who spoke it).
    var lastTurnSpan: (start: Double, end: Double) { lastTurn }

    /// The current position in the audio stream (seconds).
    var now: Double { clock.now }

    // MARK: Push-to-talk

    func beginPushToTalk() {
        begin(.pushToTalk, at: clock.now)
    }

    /// Dictation: like push-to-talk, it ends only when told to (Control let go), and nothing in it is a command.
    func beginDictation() {
        begin(.dictation, at: clock.now)
    }

    /// You talked over Genesis and the voiceprint says it's you: stop ignoring the mic from `start`, and what you're
    /// saying becomes the next request.
    func cutIn(at start: Double) {
        guard trigger == nil else { return }
        log?(String(format: "cut-in at %.1fs (your voice, no name)", start))
        liftDeafness(from: start)
        begin(.cutIn, at: start)
        bargedIn = true
        onBargeIn?()
        onPartial?(command())
    }

    /// End the current turn now (a click while listening).
    func finishNow() {
        finish()
    }

    /// Drop the current turn without sending it.
    func cancelTurn() {
        bargedIn = false
        trigger = nil
        finals = []
        volatile = ""
    }

    // MARK: Results

    private func handle(_ result: SpeechTranscriber.Result) {
        let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
        // When the words were said, not where the recogniser's range begins (it can run on through silence and
        // Genesis's own cancelled voice from the end of the previous result).
        let rangeStart = result.range.start.seconds
        let start = ListeningRules.spokenStart(rangeStart: rangeStart, firstWordStart: Ear.firstWordStart(result.text))
        let end = result.range.end.seconds
        guard !text.isEmpty else { return }
        if !result.isFinal { log?("~ " + text) }
        if result.isFinal {
            let padded = start - rangeStart > 1 ? String(format: " (range from %.1fs)", rangeStart) : ""
            log?(String(format: "%@ [%.1f–%.1fs]%@%@", text, start, end, padded, isDeaf(start, end) ? " (own voice, dropped)" : ""))
        }
        // While dictating, what the mic hears is you (Genesis's own voice is echo-cancelled): keep it all.
        if trigger != .dictation, isDeaf(start, end) {
            // Genesis is talking. The echo is cancelled, so listen for one thing only: its name, to cut in.
            if trigger == nil, wakeRange(in: text) != nil, !isEcho(text) {
                log?("barge-in: \(text)")
                liftDeafness(from: start)
                begin(.wake, at: start)
                bargedIn = true
                onBargeIn?()
                onPartial?(command())
            } else if trigger == nil, ListeningRules.mayCutIn(text, isEcho: isEcho(text)) {
                onCutInCandidate?(start, end, text) // without the name: only if the voiceprint says it's you
            }
            return
        }
        let late = trigger == nil && start < lastTurn.end // belongs to the turn that just ended

        if result.isFinal {
            volatile = ""
            let addressed = (trigger != nil && end > attendStart) || (late && end > lastTurn.start)
            onSegment?(Segment(start: wall(start), end: wall(end), text: text, addressed: addressed, audioStart: start, audioEnd: end))
            if trigger != nil {
                if trigger == .dictation {
                    // Only what was said after Control went down, even mid-sentence (word timings).
                    let mine = dictated(result, start: start)
                    if !mine.isEmpty { finals.append(mine) }
                } else if end > attendStart { finals.append(text) }
            } else if !late, wakeRange(in: text) != nil {
                begin(.wake, at: start) // the wake word only showed up in the final text
                finals.append(text)
            } else if !late, wall(start) <= followUpUntil || Date() <= followUpUntil {
                // A reply whose partial results never started the turn: the finished sentence starts it, so it isn't lost.
                begin(.followUp, at: start)
                finals.append(text)
            }
        } else {
            volatile = trigger == .dictation ? dictated(result, start: start) : text
            if trigger == nil && !late {
                if wakeRange(in: text) != nil {
                    begin(.wake, at: start)
                } else if wall(start) <= followUpUntil || Date() <= followUpUntil {
                    begin(.followUp, at: start)
                }
            }
        }
        if result.isFinal, trigger == .wake, wakeRange(in: text) != nil {
            // Did the words before the name run straight into it? Then they're part of the request.
            let pause = ListeningRules.pauseBeforeName(Ear.words(result.text), names: names)
            nameInSameBreath = pause.map { $0 <= ListeningRules.sameBreath } ?? false
        }
        if trigger != nil { onPartial?(command()) }
    }

    /// The words of a result with their times.
    private static func words(_ text: AttributedString) -> [ListeningRules.Word] {
        text.runs.compactMap { run in
            guard let r = run.audioTimeRange else { return nil }
            let piece = String(text[run.range].characters).trimmingCharacters(in: .whitespaces)
            return piece.isEmpty ? nil : ListeningRules.Word(text: piece, start: r.start.seconds, end: r.end.seconds)
        }
    }

    /// Dictation's share of a result: all of it if it began after Control went down, otherwise only the words the
    /// recogniser timed from then on (the room may have been mid-sentence when you pressed it).
    private func dictated(_ result: SpeechTranscriber.Result, start: Double) -> String {
        if start >= attendStart - 0.3 { return String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines) }
        var kept = ""
        for run in result.text.runs {
            let piece = String(result.text[run.range].characters)
            if let range = run.audioTimeRange {
                if range.start.seconds >= attendStart - 0.15 { kept += piece }
            } else if !kept.isEmpty {
                kept += piece // spaces and punctuation between kept words
            }
        }
        return kept.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func begin(_ how: Trigger, at audioTime: Double) {
        log?(String(format: "attention (%@) at %.1fs", String(describing: how), audioTime))
        trigger = how
        nameInSameBreath = false
        attendStart = audioTime
        attendWall = Date()
        finals = []
        finishing = false
        if how == .pushToTalk || how == .dictation { volatile = "" }
        followUpUntil = .distantPast
        onAttention?(how)
    }

    /// The command: everything said since attention began, minus the wake word and what came before it.
    private func command() -> String { commandParts().text }

    /// The command, and whether the name came mid-sentence (see `ListeningRules.wakeCommand`).
    private func commandParts() -> (text: String, mention: Bool) {
        var text = (finals + [volatile]).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        var mention = false
        if trigger == .wake, let r = wakeRange(in: text) {
            (text, mention) = ListeningRules.wakeCommand(text, wake: r, sameBreath: nameInSameBreath)
        }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)).isEmpty ? ("", false) : (clean, mention)
    }

    private func wakeRange(in text: String) -> Range<String.Index>? {
        let ns = text as NSString
        guard let m = wake.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return Range(m.range, in: text)
    }

    // MARK: End of turn

    private func tick() {
        guard let how = trigger, !finishing, how != .pushToTalk, how != .dictation else { return }
        let silence = Date().timeIntervalSince(lastLoud)
        let text = command()
        let sinceStart = Date().timeIntervalSince(attendWall)

        if text.isEmpty {
            // Just the name (or a follow-up that never turned into words).
            if silence > (how == .wake ? ListeningRules.nameOnlyWait : 2.5), sinceStart > 0.6 { finish() }
            return
        }
        if silence >= Ear.patience(for: text) || sinceStart > 30 { finish() }
    }

    /// How long a pause means "done", judged from how the sentence ends.
    static func patience(for text: String) -> TimeInterval {
        let t = text.lowercased().trimmingCharacters(in: .whitespaces)
        if t.hasSuffix("?") || t.hasSuffix(".") || t.hasSuffix("!") { return 0.5 }
        let last = t.split(whereSeparator: { !$0.isLetter && $0 != "'" }).last.map(String.init) ?? ""
        let hanging: Set<String> = ["and", "but", "so", "or", "um", "uh", "erm", "like", "the", "a", "an", "to", "of",
                                    "with", "because", "then", "for", "about", "if", "that", "my", "your", "is", "was"]
        if t.hasSuffix(",") || hanging.contains(last) { return 1.3 }
        return 0.75
    }

    private func finish() {
        guard let how = trigger, !finishing else { return }
        finishing = true
        let through = clock.time
        Task {
            // Force the last words out of the recogniser instead of waiting for it.
            try? await analyzer?.finalize(through: through)
            try? await Task.sleep(for: .milliseconds(40))
            let (text, mention) = commandParts()
            lastTurn = (attendStart, through.seconds)
            bargedIn = false
            log?(String(format: "command “%@”%@ after %.2fs of silence", text, mention ? " (name mid-sentence)" : "",
                        Date().timeIntervalSince(lastLoud)))
            trigger = nil
            finals = []
            volatile = ""
            finishing = false
            onCommand?(text, mention ? .mention : how)
        }
    }

    // MARK: Levels

    private func level(_ db: Float) {
        buffersHeard += 1
        levelStats.count += 1
        levelStats.peak = max(levelStats.peak, db)
        if Date().timeIntervalSince(levelStats.at) > 5 {
            log?(String(format: "audio: %d buffers, peak %.0f dB, floor %.0f dB, fed %.1fs", levelStats.count, levelStats.peak, noiseFloor, clock.now))
            levelStats = (0, -100, Date())
        }
        let threshold = max(noiseFloor + 10, -52)
        let loud = db > threshold
        if loud {
            if !deaf, Date().timeIntervalSince(lastLoud) >= ListeningRules.onsetQuiet {
                onsets.append(clock.now)
                if onsets.count > 40 { onsets.removeFirst(onsets.count - 40) }
            }
            lastLoud = Date()
        } else {
            noiseFloor = min(-30, max(-75, noiseFloor * 0.98 + db * 0.02))
        }
        let nowSpeaking = Date().timeIntervalSince(lastLoud) < 0.3 && !deaf
        if nowSpeaking != speaking {
            speaking = nowSpeaking
            onSpeech?(nowSpeaking)
        }
        // Voice level relative to the room, so the dots react the same whether the mic gain is high or low.
        onLevel?(max(0, min(1, (db - noiseFloor - 4) / 24)))
    }

    // MARK: Deafness while Genesis talks

    private func markDeaf(_ on: Bool) {
        let now = clock.now
        if on {
            guard !bargedIn else { return }
            deafSince = now
            if trigger != nil && trigger != .pushToTalk && trigger != .dictation { cancelTurn() }
        } else if let since = deafSince {
            deafIntervals.append((since, now + ListeningRules.echoTail)) // room echo tail
            deafIntervals.removeAll { $0.1 < now - 120 }
            deafSince = nil
        }
    }

    /// Was this just Genesis's own sentence leaking through? Only if every word heard is a word Genesis is saying.
    /// ("Genesis, stop" over a sentence that mentions Genesis still counts as you: "stop" isn't in it.)
    private func isEcho(_ heard: String) -> Bool {
        let words = { (s: String) in Set(s.lowercased().split(whereSeparator: { !$0.isLetter && $0 != "'" }).map(String.init)) }
        let spoken = words(speakingText)
        guard !spoken.isEmpty else { return false }
        return words(heard).isSubset(of: spoken)
    }

    /// You cut in: stop ignoring audio from the moment you started speaking.
    private func liftDeafness(from start: Double) {
        if let since = deafSince { deafIntervals.append((since, start)) }
        deafSince = nil
        // Genesis may have just stopped too: what you said from `start` isn't its voice either.
        deafIntervals = deafIntervals.map { $0.start < start && $0.end > start ? ($0.start, start) : $0 }
    }

    private func isDeaf(_ start: Double, _ end: Double) -> Bool {
        ListeningRules.isOwnVoice(spokenStart: start, end: end, talkingSince: deafSince, talked: deafIntervals, onsets: onsets)
    }

    /// The time of the first spoken word in a result (word timings are on: `.audioTimeRange`), if there is one.
    private static func firstWordStart(_ text: AttributedString) -> Double? {
        for run in text.runs {
            guard let range = run.audioTimeRange else { continue }
            if String(text[run.range].characters).contains(where: { $0.isLetter || $0.isNumber }) { return range.start.seconds }
        }
        return nil
    }

    private func wall(_ audioSeconds: Double) -> Date {
        startWall.addingTimeInterval(audioSeconds)
    }

    nonisolated private static func decibels(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let s = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return -100 }
        let n = Int(buffer.frameLength)
        var sum: Float = 0
        for i in 0..<n { sum += s[i] * s[i] }
        return 20 * log10(max((sum / Float(n)).squareRoot(), 1e-6))
    }

    static func requestAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }
}

struct EarError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// A rolling window of recent 16-bit samples, addressed by stream position; written on the audio thread.
final class SampleRing: @unchecked Sendable {
    private let lock = NSLock()
    private var store: [Int16]
    private var written: Int64 = 0 // total samples ever appended
    private var rate: Double = 16_000
    private let seconds: Double

    init(seconds: Double) {
        self.seconds = seconds
        store = Array(repeating: 0, count: Int(16_000 * seconds))
    }

    func reset(sampleRate: Double) {
        lock.withLock {
            rate = sampleRate
            store = Array(repeating: 0, count: Int(sampleRate * seconds))
            written = 0
        }
    }

    func append(_ samples: UnsafeBufferPointer<Int16>, at frame: Int64) {
        lock.withLock {
            written = frame
            for s in samples {
                store[Int(written % Int64(store.count))] = s
                written += 1
            }
        }
    }

    func slice(from start: Double, to end: Double) -> Data {
        lock.withLock {
            let first = max(Int64(start * rate), written - Int64(store.count), 0)
            let last = min(Int64(end * rate), written)
            guard last > first else { return Data() }
            var out = [Int16](repeating: 0, count: Int(last - first))
            for i in 0..<out.count { out[i] = store[Int((first + Int64(i)) % Int64(store.count))] }
            return out.withUnsafeBufferPointer { Data(buffer: $0) }
        }
    }
}

/// Audio fed to the recogniser, counted in samples; shared between the audio thread and the main actor.
final class AudioClock: @unchecked Sendable {
    private let lock = NSLock()
    private var frames: Int64 = 0
    private var rate: Int32 = 16_000

    var time: CMTime { lock.withLock { CMTime(value: frames, timescale: rate) } }
    var now: Double { time.seconds }

    func reset(sampleRate: Double) {
        lock.withLock {
            frames = 0
            rate = Int32(sampleRate)
        }
    }

    /// Advances the clock and returns the start time of the chunk just added.
    func advance(frames count: Int64) -> CMTime {
        lock.withLock {
            let start = CMTime(value: frames, timescale: rate)
            frames += count
            return start
        }
    }
}
