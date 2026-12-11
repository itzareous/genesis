import Foundation
import Observation

/// Knows your voice: a voiceprint (the average fingerprint of a few sentences you read) in data/voiceprint.json,
/// compared against each sentence heard. Fingerprints come from the voice server (tts/server.py /embed).
@MainActor @Observable
final class VoiceID {
    /// Tuned on real room audio (2026-11-22, 944 lines): other voices scored -0.15 to ~0.3, the owner ~0.5 to 0.84,
    /// with little in between. At or above `owner` it's you, at or below `stranger` someone else, in between no guess.
    static let owner: Float = 0.45
    static let stranger: Float = 0.28
    /// Lines this clearly you (and long enough) nudge the voiceprint towards how you sound in the real room.
    static let learnFrom: Float = 0.65
    static let learnRate: Float = 0.03
    /// Shorter clips give unreliable fingerprints.
    static let minimumSeconds = 1.2

    private(set) var enrolled = false
    @ObservationIgnored private var learned = 0
    @ObservationIgnored private var voiceprint: [Float] = []
    @ObservationIgnored private let file: URL
    @ObservationIgnored private let server = URL(string: "http://127.0.0.1:8179/embed")!

    init(dataDir: URL) {
        file = dataDir.appendingPathComponent("voiceprint.json")
        if let data = try? Data(contentsOf: file), let v = try? JSONDecoder().decode([Float].self, from: data), !v.isEmpty {
            voiceprint = v
            enrolled = true
        }
    }

    /// How much a clip sounds like you (cosine similarity to the voiceprint), or nil if it can't be scored.
    /// Clearly-you clips of 2.5 s or more also refine the voiceprint a little (so it adapts to the real room).
    func score(_ pcm: Data, learn: Bool = true) async -> Float? {
        guard enrolled, Double(pcm.count) >= 16_000 * 2 * Self.minimumSeconds else { return nil }
        guard let e = await embed(pcm) else { return nil }
        let similarity = Self.cosine(e, voiceprint)
        if learn, similarity >= Self.learnFrom, pcm.count >= 16_000 * 2 * 5 / 2 {
            let unit = Self.normalised(e)
            voiceprint = Self.normalised(zip(voiceprint, unit).map { $0 * (1 - Self.learnRate) + $1 * Self.learnRate })
            learned += 1
            if learned % 10 == 0, let data = try? JSONEncoder().encode(voiceprint) { try? data.write(to: file, options: .atomic) }
        }
        return similarity
    }

    /// true = you, false = clearly someone else, nil = can't tell.
    static func verdict(_ score: Float?) -> Bool? {
        guard let score else { return nil }
        if score >= owner { return true }
        if score <= stranger { return false }
        return nil
    }

    func isOwner(_ pcm: Data) async -> Bool? {
        Self.verdict(await score(pcm))
    }

    /// Learn your voice from a few clips of you speaking.
    func enroll(_ clips: [Data]) async -> Bool {
        var sum: [Float] = []
        var n: Float = 0
        for clip in clips {
            guard let e = await embed(clip) else { continue }
            let unit = Self.normalised(e)
            sum = sum.isEmpty ? unit : zip(sum, unit).map(+)
            n += 1
        }
        guard n >= 2 else { return false }
        voiceprint = Self.normalised(sum.map { $0 / n })
        guard let data = try? JSONEncoder().encode(voiceprint) else { return false }
        try? data.write(to: file, options: .atomic)
        enrolled = true
        return true
    }

    func forget() {
        try? FileManager.default.removeItem(at: file)
        voiceprint = []
        enrolled = false
    }

    private func embed(_ pcm: Data) async -> [Float]? {
        var request = URLRequest(url: server)
        request.httpMethod = "POST"
        request.httpBody = pcm
        request.timeoutInterval = 5
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let values = json["embedding"] as? [Double]
        else { return nil }
        return values.map(Float.init)
    }

    private static func normalised(_ v: [Float]) -> [Float] {
        let norm = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return norm > 0 ? v.map { $0 / norm } : v
    }

    private static func cosine(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        let dot = zip(a, b).reduce(0) { $0 + $1.0 * $1.1 }
        let na = a.reduce(0) { $0 + $1 * $1 }.squareRoot()
        let nb = b.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return dot / max(na * nb, 1e-9)
    }
}
