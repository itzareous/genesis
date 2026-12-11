import Foundation

/// The ear's decisions that don't need a microphone, kept apart so they can be tested on their own
/// (scripts/listening-rules-test.swift, scripts/listening-replay.swift). Times are positions in the audio stream, in seconds.
enum ListeningRules {
    /// A stretch of audio when Genesis was talking (its voice is echo-cancelled, so what's heard then isn't you).
    typealias Span = (start: Double, end: Double)

    /// Was this result Genesis hearing its own voice? Judged from when its words were spoken (`spokenStart`), not the
    /// recogniser's range: a range runs on from the end of the previous result, through silence and Genesis's own
    /// (cancelled) voice, so a reply you start after Genesis stops used to look like it was said while Genesis talked.
    /// `talked` spans include the room's echo tail (`echoTail`) after Genesis stopped. `onsets`: when the mic heard
    /// someone start speaking (louder than the room after a quiet moment), outside Genesis's own talking.
    static func isOwnVoice(spokenStart: Double, end: Double, talkingSince: Double?, talked: [Span], onsets: [Double] = []) -> Bool {
        if let since = talkingSince, end > since { return true }
        let mid = (spokenStart + end) / 2
        guard let span = talked.first(where: { mid >= $0.start && mid <= $0.end }) else { return false }
        // It overlaps Genesis talking, but it carries on well after Genesis stopped and someone started speaking
        // then: those are your words. (The recogniser's range and, for partial results, its word times run on from
        // before, so on their own they make a reply look like it was said while Genesis talked.)
        let stopped = span.end - echoTail
        let carriesOn = end > span.end + 0.8
        let spokeAfter = onsets.contains { $0 >= stopped - 0.2 && $0 <= end }
        return !(carriesOn && spokeAfter)
    }

    /// After just the name ("Genesis…"), how long a pause before it answers "I'm listening": long enough for the
    /// breath people take before the rest ("…can you hear me?"), which used to get talked over after 1 s. The pop
    /// sound and the listening dots already show it heard its name.
    static let nameOnlyWait = 4.0

    /// How long after Genesis stops the room may still echo its voice.
    static let echoTail = 0.35

    /// A new stretch of speech: louder than the room, after at least this long without.
    static let onsetQuiet = 0.3

    /// While Genesis is talking, can what you said cut it off without its name? Only at least `cutInWords` real words
    /// (not "yeah, yeah", "um, okay") that aren't Genesis's own sentence coming back. The app then also checks the
    /// voiceprint says it's you, so other people and the TV can't.
    static func mayCutIn(_ text: String, isEcho: Bool) -> Bool {
        !isEcho && meaningfulWords(Substring(text)) >= cutInWords
    }

    static let cutInWords = 3

    /// What a wake-word turn asks, given where the name (`wake`, its range in `text`) was heard.
    /// - The name at the start ("Genesis, what's the time?", "So, Genesis…"): the words after it.
    /// - The name later in a sentence, with words after it or as a question ("…open Claude and resume Genesis please",
    ///   "What's the weather, Genesis?"): the whole sentence, which is the request, flagged as a `mention`: you may
    ///   have been talking about Genesis to someone else, which the engine then stays silent for.
    /// `sameBreath`: the words before the name ran straight into it (see `pauseBeforeName`). Otherwise they were a
    /// separate thing, often other people talking in the room, and only what follows the name counts.
    static func wakeCommand(_ text: String, wake: Range<String.Index>, sameBreath: Bool) -> (text: String, mention: Bool) {
        let before = meaningfulWords(text[..<wake.lowerBound])
        let after = String(text[wake.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        // Nothing after the name and not a question ("…a documentary called Genesis."): the words before were likely
        // the room, and your request is still to come, so it's the name on its own (it waits for the rest).
        let nothingAfter = after.trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)).isEmpty
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?")
        if before < 2 || !sameBreath || (nothingAfter && !question) { return (after, false) }
        return (text.trimmingCharacters(in: .whitespacesAndNewlines), true)
    }

    /// A recognised word and when it was said (finished results carry reliable word times).
    struct Word {
        let text: String
        let start: Double
        let end: Double
    }

    /// The pause between the word before the name and the name, when the name comes after other words in the same
    /// result; nil when the name starts it.
    static func pauseBeforeName(_ words: [Word], names: Set<String>) -> Double? {
        var previousEnd: Double?
        for w in words {
            if names.contains(w.text.lowercased().filter(\.isLetter)) { return previousEnd.map { w.start - $0 } }
            if w.text.contains(where: { $0.isLetter || $0.isNumber }) { previousEnd = w.end }
        }
        return nil
    }

    /// Words before the name count as part of the request only if the name followed them within this long.
    static let sameBreath = 0.5

    /// Words that carry meaning (not "um", "so", "okay"…), to tell "So, um, Genesis…" from "…resume Genesis".
    static func meaningfulWords(_ s: Substring) -> Int {
        let filler: Set<String> = ["um", "uh", "erm", "er", "so", "okay", "ok", "hey", "yo", "yeah", "right", "and", "well",
                                   "like", "oh", "hi", "hello", "please", "now"]
        return s.lowercased().split(whereSeparator: { !$0.isLetter && $0 != "'" }).filter { !filler.contains(String($0)) }.count
    }

    /// When the words were actually said: the first word's own time when the recogniser gives one, else the range's.
    static func spokenStart(rangeStart: Double, firstWordStart: Double?) -> Double {
        guard let first = firstWordStart else { return rangeStart }
        return max(rangeStart, first)
    }
}
