import Foundation
import Observation
import SwiftUI

/// The download's natural voice (Kokoro on the Mac's GPU, plus the voiceprint model's runtime), fetched on first launch:
/// the app doesn't ship 1.5 GB of Python. With the uv that ships inside the app it gets its own Python, installs the
/// pinned packages (tts/requirements.txt) into Application Support/Genesis/tts/.venv, then the voice model itself.
/// Until it's done, Genesis speaks with the Mac's own voice; the engine switches over when told it's ready.
/// From source none of this runs: the repo's tts/.venv is set up by hand (README).
@MainActor @Observable
final class VoiceDownload {
    static let shared = VoiceDownload()

    enum Phase: Equatable {
        case idle
        case running(stage: String, fraction: Double)
        case failed(String)
        case done
    }
    var phase: Phase = .idle

    private var tts: URL { Locations.home.appendingPathComponent("tts") }
    private var venv: URL { tts.appendingPathComponent(".venv") }
    /// Written last, once everything is in place; a half-finished download doesn't count.
    private var marker: URL { tts.appendingPathComponent(".ready") }

    /// The download still has to fetch its voice.
    var needed: Bool { Locations.packaged && !FileManager.default.fileExists(atPath: marker.path) }

    /// What's fetched in total, measured on a clean download: Python (72 MB), the packages as uv unpacks them into its
    /// cache (1.32 GB; the environment is then a copy of those, so it isn't counted twice) and the Kokoro model (348 MB).
    private static let expectedBytes: Double = 1_740_000_000

    /// Start (or retry) the download. `ready` is called once it's done, to tell the engine.
    func start(ready: @escaping @MainActor () -> Void) {
        guard needed else { return }
        if case .running = phase { return }
        phase = .running(stage: "Getting ready", fraction: 0)
        let (model, voice) = Self.voiceSettings()
        let tts = tts, venv = venv, marker = marker
        let cache = tts.appendingPathComponent("cache")
        let hfHome = ProcessInfo.processInfo.environment["HF_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/huggingface")
        let hub = hfHome.appendingPathComponent("hub/models--\(model.replacingOccurrences(of: "/", with: "--"))")
        let python = tts.appendingPathComponent("python")
        let log = Locations.home.appendingPathComponent("data/voice-download.log")
        Task.detached {
            let progress = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    let bytes = await Task.detached { Self.size(of: python) + Self.size(of: cache) + Self.size(of: hub) }.value
                    if case .running(let stage, let shown) = self?.phase { // only ever forwards
                        self?.phase = .running(stage: stage, fraction: max(shown, min(0.98, Double(bytes) / Self.expectedBytes)))
                    }
                    try? await Task.sleep(for: .seconds(1.5))
                }
            }
            defer { progress.cancel() }
            do {
                try FileManager.default.createDirectory(at: tts, withIntermediateDirectories: true)
                try? FileManager.default.removeItem(at: marker)
                guard let uv = Locations.bundledTool("uv") else { throw Failure("uv is missing from the app") }
                await self.stage("Getting Python")
                try Self.run(uv, ["venv", "--managed-python", "--python", "3.12", "--clear", venv.path], log: log, cache: cache)
                await self.stage("Getting the voice's software")
                let requirements = Locations.engine.appendingPathComponent("tts/requirements.txt")
                // --compile-bytecode: Python's compiled files are written once, here, rather than on first use. A clean
                // test once ended with espeak-ng unable to find its data until those caches were cleared.
                try Self.run(uv, ["pip", "install", "--compile-bytecode", "--python", venv.appendingPathComponent("bin/python").path,
                                  "-r", requirements.path], log: log, cache: cache)
                await self.stage("Getting the voice")
                // Load the model and say one word in the chosen voice: fetches exactly what speaking needs.
                let warmUp = """
                import sys
                from mlx_audio.tts.utils import load
                model, voice = load(sys.argv[1]), sys.argv[2]
                for _ in model.generate(text="Hello.", voice=voice, speed=1.0, lang_code=voice[0] if voice[:1] in ("a", "b") else "a"):
                    pass
                """
                let py = venv.appendingPathComponent("bin/python")
                do {
                    try Self.run(py, ["-c", warmUp, model, voice], log: log, cache: cache)
                } catch {
                    // Once more, after clearing the voice libraries' compiled caches (see above); a network blip also
                    // gets a second chance this way (the model files already fetched are kept).
                    Self.clearCaches(venv)
                    try Self.run(py, ["-c", warmUp, model, voice], log: log, cache: cache)
                }
                try? FileManager.default.removeItem(at: cache) // packages are copied into the environment; the cache is spare
                FileManager.default.createFile(atPath: marker.path, contents: Data())
                await MainActor.run {
                    self.phase = .done
                    ready()
                }
            } catch {
                let message = (error as? Failure)?.message ?? error.localizedDescription
                await MainActor.run { self.phase = .failed(message) }
            }
        }
    }

    private func stage(_ name: String) {
        if case .running(_, let fraction) = phase { phase = .running(stage: name, fraction: fraction) }
    }

    /// The voice model and voice from the settings (the example's defaults when unset).
    private static func voiceSettings() -> (String, String) {
        let url = Locations.home.appendingPathComponent("genesis.config.json")
        let config = (try? JSONSerialization.jsonObject(with: Data(contentsOf: url))) as? [String: Any] ?? [:]
        let tts = (config["voice"] as? [String: Any])?["tts"] as? [String: Any] ?? [:]
        return (tts["model"] as? String ?? "mlx-community/Kokoro-82M-bf16", tts["voice"] as? String ?? "bf_emma")
    }

    struct Failure: Error { let message: String; init(_ m: String) { message = m } }

    /// Run one step, its output appended to the log; a failure says what didn't work, in a line.
    nonisolated private static func run(_ tool: URL, _ args: [String], log: URL, cache: URL) throws {
        let p = Process()
        p.executableURL = tool
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = Locations.path(env["PATH"])
        let home = Locations.home.appendingPathComponent("tts")
        env["UV_PYTHON_INSTALL_DIR"] = home.appendingPathComponent("python").path // its own Python, not the Mac's
        env["UV_CACHE_DIR"] = cache.path
        env["UV_LINK_MODE"] = "copy"
        env["UV_NO_CONFIG"] = "1"
        env.removeValue(forKey: "VIRTUAL_ENV")
        p.environment = env
        if !FileManager.default.fileExists(atPath: log.path) { FileManager.default.createFile(atPath: log.path, contents: nil) }
        let handle = try FileHandle(forWritingTo: log)
        handle.seekToEndOfFile()
        handle.write(Data("\n$ \(tool.lastPathComponent) \(args.first ?? "")\n".utf8))
        p.standardOutput = handle
        p.standardError = handle
        try p.run()
        p.waitUntilExit()
        try? handle.close()
        guard p.terminationStatus == 0 else {
            let tail = (try? String(contentsOf: log, encoding: .utf8))?.split(separator: "\n").last.map(String.init) ?? ""
            let offline = tail.localizedCaseInsensitiveContains("network") || tail.localizedCaseInsensitiveContains("connect")
                || tail.localizedCaseInsensitiveContains("resolve")
            throw Failure(offline ? "No internet connection, or the download was interrupted." : "A step didn't finish: \(tail.prefix(160))")
        }
    }

    /// Bytes in a folder's files. Links aren't followed: the Hugging Face cache's snapshot links point at blobs that are
    /// counted where they are.
    nonisolated private static func size(of dir: URL) -> Int {
        guard let items = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { return 0 }
        var total = 0
        for case let url as URL in items {
            if let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), values.isRegularFile == true {
                total += values.fileSize ?? 0
            }
        }
        return total
    }

    /// The compiled caches of the packages that drive espeak-ng (Kokoro's fallback for words it doesn't know).
    nonisolated private static func clearCaches(_ venv: URL) {
        let site = venv.appendingPathComponent("lib/python3.12/site-packages")
        for package in ["espeakng_loader", "phonemizer", "misaki"] {
            guard let items = FileManager.default.enumerator(at: site.appendingPathComponent(package), includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in items where url.lastPathComponent == "__pycache__" {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
}

/// The download's progress, where the voice is chosen (setup and Settings → Voice). Nothing shows once it's there,
/// or when run from source.
struct VoiceDownloadRow: View {
    let model: Genesis
    var download = VoiceDownload.shared

    var body: some View {
        if Locations.packaged, download.needed || download.phase == .done {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Image(systemName: download.phase == .done ? "checkmark.circle.fill" : "arrow.down.circle").font(.system(size: 17))
                        .foregroundStyle(download.phase == .done ? Color.green : Theme.text)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.system(size: 14.5, weight: .semibold))
                        Text(note).font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 10)
                    if case .failed = download.phase {
                        RoundButton(title: "Try again") { download.start { model.voiceDownloaded() } }
                    } else if case .idle = download.phase {
                        RoundButton(title: "Download") { download.start { model.voiceDownloaded() } }
                    }
                }
                if case .running(_, let fraction) = download.phase {
                    ProgressView(value: fraction).progressViewStyle(.linear).tint(.white)
                        .accessibilityLabel("Voice download \(Int(fraction * 100)) percent")
                }
            }
            .padding(16)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private var title: String {
        switch download.phase {
        case .idle: "The natural voice isn't downloaded yet"
        case .running(let stage, let fraction): "\(stage)… \(Int(fraction * 100))%"
        case .failed: "The voice download stopped"
        case .done: "Natural voice ready"
        }
    }

    private var note: String {
        switch download.phase {
        case .failed(let why): "\(why) Until it's there, Genesis speaks with the Mac's voice."
        case .done: "Genesis speaks with it from now on, and your voiceprint can be taught."
        default: "About 1.7 GB, once. Until it's there, Genesis speaks with the Mac's voice, and the voiceprint waits."
        }
    }
}
