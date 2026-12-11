import AVFoundation
import Foundation

/// Plays Genesis's voice, one sentence file at a time.
///
/// While the ear is listening, playback goes through the ear's own audio engine, which has Apple's voice
/// processing on: the mic then cancels Genesis's voice, so you can talk over it. Otherwise it uses a plain engine.
/// Either way, `onLevel` reports how loud the voice is right now, for the face's mouth.
@MainActor
final class VoiceOut {
    var onLevel: ((Float) -> Void)?
    /// Testing only (genesis://test/voice-volume?v=0): Genesis "speaks" silently, so a test can play your voice over
    /// it without its voice in the mic, as echo cancellation would have it.
    var volume: Float = 1 { didSet { player.volume = volume } }

    private let player = AVAudioPlayerNode()
    private let fallback = AVAudioEngine()
    private weak var host: AVAudioEngine?
    private let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
    private var envelope: [Float] = [] // loudness per 20 ms of the current sentence
    private var ticker: Timer?
    private var finish: (() -> Void)?

    /// Play a file; `done` runs when it has played out or was stopped.
    func play(_ url: URL, through ear: AVAudioEngine?, done: @escaping () -> Void) {
        stop()
        guard let buffer = load(url) else { return done() }
        envelope = Self.envelope(of: buffer)
        do {
            try attach(to: ear ?? fallback)
        } catch {
            return done()
        }
        finish = done
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in self?.ended() }
        }
        player.play()
        ticker = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    func stop() {
        guard finish != nil else { return }
        player.stop() // fires the completion handler
        ended()
    }

    private func ended() {
        ticker?.invalidate()
        ticker = nil
        onLevel?(0)
        let done = finish
        finish = nil
        done?()
    }

    /// Which part of the sentence is playing now, as a loudness for the mouth.
    private func tick() {
        guard let node = player.lastRenderTime, let time = player.playerTime(forNodeTime: node) else { return }
        let i = Int(Double(time.sampleTime) / time.sampleRate / 0.02)
        onLevel?(i >= 0 && i < envelope.count ? envelope[i] : 0)
    }

    private func attach(to engine: AVAudioEngine) throws {
        if host !== engine {
            if let old = host, player.engine === old { old.detach(player) }
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            host = engine
        }
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
    }

    /// The whole file as 48 kHz mono, whatever it was recorded at.
    private func load(_ url: URL) -> AVAudioPCMBuffer? {
        guard let file = try? AVAudioFile(forReading: url),
              let source = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: source)) != nil,
              let converter = AVAudioConverter(from: file.processingFormat, to: format)
        else { return nil }
        let capacity = AVAudioFrameCount(Double(source.frameLength) * format.sampleRate / file.processingFormat.sampleRate) + 1024
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed { status.pointee = .endOfStream; return nil }
            fed = true
            status.pointee = .haveData
            return source
        }
        return error == nil ? out : nil
    }

    private static func envelope(of buffer: AVAudioPCMBuffer) -> [Float] {
        guard let s = buffer.floatChannelData?[0] else { return [] }
        let window = Int(buffer.format.sampleRate * 0.02)
        let n = Int(buffer.frameLength)
        return stride(from: 0, to: n, by: window).map { start in
            let end = min(n, start + window)
            var sum: Float = 0
            for i in start..<end { sum += s[i] * s[i] }
            let db = 20 * log10(max((sum / Float(max(1, end - start))).squareRoot(), 1e-6))
            return max(0, min(1, (db + 45) / 35))
        }
    }
}
