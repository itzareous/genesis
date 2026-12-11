// The listening rules on their own: what counts as Genesis hearing its own voice. No microphone.
//   swiftc -parse-as-library -o /tmp/listening-rules-test mac/Sources/Genesis/ListeningRules.swift scripts/listening-rules-test.swift && /tmp/listening-rules-test
import Foundation

@main
struct ListeningRulesTest {
    static func main() {
        var failures = 0
        func check(_ label: String, _ ok: Bool) {
            print("\(ok ? "PASS" : "FAIL")  \(label)")
            if !ok { failures += 1 }
        }
        typealias R = ListeningRules
        // Genesis talked from 115.9 s to 122.7 s (the 3:51 PM moment in the recording), plus the echo tail.
        let talked: [R.Span] = [(115.9, 122.7 + R.echoTail)]

        check("while Genesis is still talking, what's heard is its own voice",
              R.isOwnVoice(spokenStart: 118, end: 121, talkingSince: 115.9, talked: []))
        check("words heard inside its talking time are its own voice",
              R.isOwnVoice(spokenStart: 117, end: 120, talkingSince: nil, talked: talked, onsets: []))
        check("your reply after it stops is you, even though the recogniser's range starts while it talked (the bug)",
              !R.isOwnVoice(spokenStart: 114.2, end: 126.0, talkingSince: nil, talked: talked, onsets: [124.9]))
        check("…and the old judgement (no onsets) got that wrong",
              R.isOwnVoice(spokenStart: 114.2, end: 126.0, talkingSince: nil, talked: talked))
        check("a result that runs on but with nobody starting to speak after it stopped stays its own voice",
              R.isOwnVoice(spokenStart: 114.2, end: 126.0, talkingSince: nil, talked: talked, onsets: [110.0]))
        check("a result that barely outlasts its voice (echo tail) stays its own voice",
              R.isOwnVoice(spokenStart: 116, end: 123.4, talkingSince: nil, talked: talked, onsets: [122.9]))
        check("speech clearly after it stopped is you",
              !R.isOwnVoice(spokenStart: 124.9, end: 131.9, talkingSince: nil, talked: talked, onsets: [124.9]))
        check("a word time that's earlier than the range is ignored",
              R.spokenStart(rangeStart: 124.9, firstWordStart: 114.2) == 124.9)
        check("the first word's time is used when it's later than the range",
              R.spokenStart(rangeStart: 114.2, firstWordStart: 124.9) == 124.9)
        check("no word times: the range is used",
              R.spokenStart(rangeStart: 114.2, firstWordStart: nil) == 114.2)

        // Where the name is in the sentence.
        let wake = try! NSRegularExpression(pattern: "\\b(?:hey|ok|okay|yo)?[\\s,]*(?:genesis|jenesis)\\b[\\s,.!?]*", options: .caseInsensitive)
        func cmd(_ s: String, sameBreath: Bool = true) -> (text: String, mention: Bool) {
            let m = wake.firstMatch(in: s, range: NSRange(s.startIndex..., in: s))!
            return R.wakeCommand(s, wake: Range(m.range, in: s)!, sameBreath: sameBreath)
        }
        var c = cmd("Genesis, what's the time?")
        check("name first: the words after it (“\(c.text)”)", c.text == "what's the time?" && !c.mention)
        c = cmd("Hey Genesis what's on my calendar")
        check("“hey Genesis”: the words after it (“\(c.text)”)", c.text == "what's on my calendar" && !c.mention)
        c = cmd("So, um, Genesis, open Safari")
        check("fillers before the name don't count (“\(c.text)”)", c.text == "open Safari" && !c.mention)
        c = cmd("Genesis.")
        check("just the name: nothing", c.text.isEmpty && !c.mention)
        c = cmd("Yeah, um, so can you open my terminal and open Claude and resume Genesis please.")
        check("the recording: the whole request, not “please” (“\(c.text)”)", c.text.hasPrefix("Yeah, um, so can you open my terminal") && c.mention)
        c = cmd("What's the weather like today, Genesis?")
        check("name at the end: the whole question", c.text == "What's the weather like today, Genesis?" && c.mention)
        c = cmd("I was telling Priya about Genesis yesterday")
        check("talking about Genesis: the sentence, flagged as a mention for the engine to judge", c.mention)

        c = cmd("And as a, I can follow... Genesis.", sameBreath: false)
        check("room talk, a pause, then the name: just the name (“\(c.text)”)", c.text.isEmpty && !c.mention)

        // The pause before the name, from word times.
        let names: Set<String> = ["genesis"]
        let w = { (t: String, a: Double, b: Double) in R.Word(text: t, start: a, end: b) }
        let p1 = R.pauseBeforeName([w("resume", 10.0, 10.4), w("Genesis", 10.45, 10.9), w("please.", 10.95, 11.3)], names: names)
        check("“…resume Genesis please”: no pause before the name (\(p1 ?? -1) s)", p1 != nil && p1! <= R.sameBreath)
        let p2 = R.pauseBeforeName([w("follow...", 2.0, 2.5), w("Genesis.", 4.1, 4.6)], names: names)
        check("room talk then the name after a pause: \(p2 ?? -1) s", p2 != nil && p2! > R.sameBreath)
        let p3 = R.pauseBeforeName([w("Genesis,", 1.0, 1.4), w("open", 1.5, 1.7)], names: names)
        check("the name first: no pause to measure", p3 == nil)

        c = cmd("And then there was this documentary called... Genesis.")
        check("room talk running into the name, nothing after: the name on its own, waits for the request", c.text.isEmpty && !c.mention)

        // Cutting in without the name, while Genesis talks (the voiceprint is checked after this).
        check("“yeah, yeah” doesn't cut in", !R.mayCutIn("Yeah, yeah.", isEcho: false))
        check("“oh, so yeah, yeah, I'm in” (2 real words) doesn't cut in", !R.mayCutIn("Oh, so yeah, yeah, I'm in.", isEcho: false))
        check("“um, okay, right” doesn't cut in", !R.mayCutIn("Um, okay, right.", isEcho: false))
        check("“wait, what about tomorrow?” cuts in", R.mayCutIn("Wait, what about tomorrow?", isEcho: false))
        check("“okay stop, open my calendar” cuts in", R.mayCutIn("Okay stop, open my calendar.", isEcho: false))
        check("its own sentence coming back doesn't cut in", !R.mayCutIn("light rain after six this evening", isEcho: true))

        print(failures == 0 ? "\nall passed" : "\n\(failures) FAILED")
        exit(failures == 0 ? 0 : 1)
    }
}
