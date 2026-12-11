// Replays a recorded scene through Apple's on-device recogniser (the same SpeechTranscriber settings as the ear) and
// checks which results the listening rules would take as Genesis's own voice.
//
// Build and run (no microphone, nothing played aloud):
//   swiftc -parse-as-library -o /tmp/listening-replay mac/Sources/Genesis/ListeningRules.swift scripts/listening-replay.swift
//   /tmp/listening-replay scene.wav <genesisStart> <genesisEnd> <replyStart>
// genesisStart/End: when Genesis was talking (seconds into the file); replyStart: when your reply begins.
import AVFoundation
import Foundation
import Speech

final class OnsetBox: @unchecked Sendable {
    var list: [Double] = []
    var lastLoud = -10.0
}

@main
struct ListeningReplay {
    static func decibels(_ b: AVAudioPCMBuffer) -> Float {
        let n = Int(b.frameLength)
        guard n > 0 else { return -100 }
        var sum: Float = 0
        if let s = b.int16ChannelData?[0] { for i in 0..<n { let v = Float(s[i]) / 32768; sum += v * v } }
        else if let s = b.floatChannelData?[0] { for i in 0..<n { sum += s[i] * s[i] } }
        return 10 * log10(max(sum / Float(n), 1e-10))
    }

    static func main() async throws {
        let args = CommandLine.arguments
        guard args.count == 5, let talkFrom = Double(args[2]), let talkTo = Double(args[3]), let replyAt = Double(args[4]) else {
            print("usage: listening-replay scene.wav genesisStart genesisEnd replyStart")
            exit(2)
        }
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: args[1]))
        let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en_GB")) ?? Locale(identifier: "en_US")
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults],
                                            attributeOptions: [.audioTimeRange])
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let talked: [ListeningRules.Span] = [(talkFrom, talkTo + ListeningRules.echoTail)] // + the room's echo tail
        let onsetBox = OnsetBox()

        var failures = 0
        var oldDropped = 0
        let reader = Task {
            for try await r in transcriber.results {
                let text = String(r.text.characters).trimmingCharacters(in: .whitespaces)
                guard !text.isEmpty else { continue }
                let rangeStart = r.range.start.seconds, end = r.range.end.seconds
                var first: Double?
                for run in r.text.runs {
                    if let tr = run.audioTimeRange, String(r.text[run.range].characters).contains(where: { $0.isLetter }) {
                        first = tr.start.seconds
                        break
                    }
                }
                let spoken = ListeningRules.spokenStart(rangeStart: rangeStart, firstWordStart: first)
                let old = ListeningRules.isOwnVoice(spokenStart: rangeStart, end: end, talkingSince: nil, talked: talked)
                let new = ListeningRules.isOwnVoice(spokenStart: spoken, end: end, talkingSince: nil, talked: talked, onsets: onsetBox.list)
                // Ground truth from how the scene was built: anything still being heard well after the reply began is it.
                let isReply = end > replyAt + 0.3
                if isReply && old { oldDropped += 1 }
                let ok = !isReply || !new
                if !ok { failures += 1 }
                if r.isFinal, text.lowercased().contains("genesis") {
                    let words = r.text.runs.compactMap { run -> ListeningRules.Word? in
                        guard let tr = run.audioTimeRange else { return nil }
                        let piece = String(r.text[run.range].characters).trimmingCharacters(in: .whitespaces)
                        return piece.isEmpty ? nil : ListeningRules.Word(text: piece, start: tr.start.seconds, end: tr.end.seconds)
                    }
                    let pause = ListeningRules.pauseBeforeName(words, names: ["genesis"])
                    print(String(format: "NAME  pause before the name: %@  → %@", pause.map { String(format: "%.2f s", $0) } ?? "none (name first)",
                                 (pause.map { $0 <= ListeningRules.sameBreath } ?? false) ? "same breath: whole sentence" : "separate: only what follows"))
                }
                print(String(format: "%@ %@ range %.1f–%.1f, words from %.1f  old: %@  new: %@  “%@”",
                             ok ? "PASS" : "FAIL", r.isFinal ? "final" : "partial", rangeStart, end, spoken,
                             old ? "own voice" : "you", new ? "own voice" : "you", String(text.prefix(60))))
            }
        }
        // Fed in real time, 0.1 s at a time, as the microphone does: partial results then end where the audio so far ends.
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]),
              let source = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              let converter = AVAudioConverter(from: file.processingFormat, to: format) else { throw CocoaError(.featureUnsupported) }
        try file.read(into: source)
        let total = AVAudioFrameCount(Double(source.frameLength) * format.sampleRate / file.processingFormat.sampleRate) + 1024
        let all = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: total)!
        var fed = false
        var err: NSError?
        converter.convert(to: all, error: &err) { _, status in
            if fed { status.pointee = .endOfStream; return nil }
            fed = true
            status.pointee = .haveData
            return source
        }
        let (stream, input) = AsyncStream<AnalyzerInput>.makeStream()
        try await analyzer.start(inputSequence: stream)
        let chunk = AVAudioFrameCount(format.sampleRate / 10)
        var at: AVAudioFramePosition = 0
        while at < AVAudioFramePosition(all.frameLength) {
            let n = min(chunk, all.frameLength - AVAudioFrameCount(at))
            let piece = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: n)!
            piece.frameLength = n
            let bytes = Int(n) * Int(format.streamDescription.pointee.mBytesPerFrame)
            if let src = all.int16ChannelData?[0], let dst = piece.int16ChannelData?[0] {
                memcpy(dst, src + Int(at), bytes)
            } else if let src = all.floatChannelData?[0], let dst = piece.floatChannelData?[0] {
                memcpy(dst, src + Int(at), bytes)
            }
            // The ear's loudness rule: louder than the room after a quiet moment, while Genesis isn't talking.
            let t = Double(at) / format.sampleRate
            let db = Self.decibels(piece)
            if db > -45 {
                if !(t >= talkFrom && t <= talkTo), t - onsetBox.lastLoud >= ListeningRules.onsetQuiet { onsetBox.list.append(t) }
                onsetBox.lastLoud = t
            }
            input.yield(AnalyzerInput(buffer: piece, bufferStartTime: CMTime(value: at, timescale: CMTimeScale(format.sampleRate))))
            at += AVAudioFramePosition(n)
            try await Task.sleep(for: .milliseconds(100))
        }
        input.finish()
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        _ = try await reader.value
        print("\nspeech onsets: \(onsetBox.list.map { String(format: "%.1f", $0) })")
        print("reply results the old rule took as Genesis's own voice: \(oldDropped)")
        print(failures == 0 ? "all reply results heard as you" : "\(failures) FAILED")
        exit(failures == 0 ? 0 : 1)
    }
}
