import AppKit

/// Little synthesised sounds for the dots: a tick for each of a countdown's last seconds (rising in pitch),
/// a two-note chime at zero, and dictation's start and done blips. Generated in code, so there are no sound files to ship.
@MainActor
enum Chime {
    private static var cache: [String: NSSound] = [:]

    /// `secondsLeft` 5…1: higher and a touch louder as it gets closer.
    static func tick(_ secondsLeft: Int) {
        let step = Double(max(0, 5 - secondsLeft)) // 0 at "5", 4 at "1"
        play("tick\(secondsLeft)", notes: [(frequency: 660 * pow(1.06, step), seconds: 0.09)], volume: Float(0.32 + 0.05 * step))
    }

    static func done() {
        play("done", notes: [(frequency: 880, seconds: 0.16), (frequency: 1318.5, seconds: 0.42)], volume: 0.5)
    }

    /// Dictation: a soft rising blip as it starts listening, and a soft falling one as the words go in.
    static func dictationStart() {
        play("dictationStart", notes: [(frequency: 660, seconds: 0.06), (frequency: 990, seconds: 0.14)], volume: 0.22)
    }

    static func dictationDone() {
        play("dictationDone", notes: [(frequency: 990, seconds: 0.06), (frequency: 740, seconds: 0.14)], volume: 0.2)
    }

    private static func play(_ key: String, notes: [(frequency: Double, seconds: Double)], volume: Float) {
        let sound = cache[key] ?? NSSound(data: wav(notes))
        cache[key] = sound
        sound?.stop()
        sound?.volume = volume
        sound?.play()
    }

    /// Soft sine notes with a quick attack and an exponential fade (a bell-ish "blip"), as 16-bit mono WAV.
    private static func wav(_ notes: [(frequency: Double, seconds: Double)]) -> Data {
        let rate = 44_100.0
        var samples: [Int16] = []
        for note in notes {
            let n = Int(rate * note.seconds)
            for i in 0..<n {
                let t = Double(i) / rate
                let attack = min(1, t / 0.004)
                let fade = exp(-t * 7 / note.seconds)
                let tone = sin(2 * .pi * note.frequency * t) + 0.25 * sin(2 * .pi * note.frequency * 2 * t) // a little shimmer
                samples.append(Int16(max(-1, min(1, tone * 0.55 * attack * fade)) * 32_767))
            }
        }
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        let bytes = UInt32(samples.count * 2)
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + bytes)
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(UInt32(rate)); u32(UInt32(rate) * 2); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(bytes)
        samples.withUnsafeBytes { d.append(contentsOf: $0) }
        return d
    }
}
