import Foundation
import Observation
import Speech

/// What the setup checklist fetches besides the voice (VoiceDownload): the Mac's on-device speech model, the Whisper
/// model for Telegram voice notes, and the crew's web browser. Each knows whether it's there already, can start (or
/// retry), and reports progress; "Set up everything" starts them all at once.
@MainActor @Observable
final class SetupTasks {
    static let shared = SetupTasks()

    typealias Phase = VoiceDownload.Phase

    var speech: Phase = .idle
    var whisper: Phase = .idle
    var browser: Phase = .idle

    /// Look at what's already there (on opening the checklist).
    func refresh() async {
        if whisperReady { whisper = .done }
        if browserReady { browser = .done }
        if case .running = speech { return }
        speech = await Self.speechInstalled() ? .done : speech == .done ? .idle : speech
    }

    // MARK: On-device speech (Apple's model: hearing its name and what you say)

    private static func transcriber() async -> SpeechTranscriber {
        let config = (try? JSONSerialization.jsonObject(with: Data(contentsOf: Locations.home.appendingPathComponent("genesis.config.json")))) as? [String: Any]
        let wanted = Locale(identifier: (config?["voice"] as? [String: Any])?["locale"] as? String ?? "en_GB")
        let loc = await SpeechTranscriber.supportedLocale(equivalentTo: wanted) ?? Locale(identifier: "en_US")
        return SpeechTranscriber(locale: loc, transcriptionOptions: [], reportingOptions: [], attributeOptions: [])
    }

    /// Nothing left to install for it (macOS has no installation request to make): the model is on this Mac.
    static func speechInstalled() async -> Bool {
        ((try? await AssetInventory.assetInstallationRequest(supporting: [transcriber()])) ?? nil) == nil
    }

    func startSpeech() {
        if case .running = speech { return }
        speech = .running(stage: "Getting the speech model", fraction: 0)
        Task {
            do {
                if let request = try await AssetInventory.assetInstallationRequest(supporting: [Self.transcriber()]) {
                    let watch = Task { @MainActor in
                        while !Task.isCancelled {
                            self.speech = .running(stage: "Getting the speech model", fraction: request.progress.fractionCompleted)
                            try? await Task.sleep(for: .seconds(0.5))
                        }
                    }
                    defer { watch.cancel() }
                    try await request.downloadAndInstall()
                }
                speech = .done
            } catch {
                speech = .failed("macOS couldn't fetch its speech model: \(error.localizedDescription)")
            }
        }
    }

    // MARK: Whisper (Telegram voice notes)

    /// The model file named in the settings (voice.whisperModel), relative to the user's folder.
    private var whisperFile: URL {
        let config = (try? JSONSerialization.jsonObject(with: Data(contentsOf: Locations.home.appendingPathComponent("genesis.config.json")))) as? [String: Any]
        let path = (config?["voice"] as? [String: Any])?["whisperModel"] as? String ?? "models/ggml-small.en-q5_1.bin"
        return path.hasPrefix("/") ? URL(fileURLWithPath: path) : Locations.home.appendingPathComponent(path)
    }

    var whisperReady: Bool { FileManager.default.fileExists(atPath: whisperFile.path) }

    /// Checksums of the models Genesis offers, from whisper.cpp's model page; others download unchecked.
    private static let whisperSums = [
        "ggml-small.en-q5_1.bin": "bfdff4894dcb76bbf647d56263ea2a96645423f1669176f4844a1bf8e478ad30",
    ]

    func startWhisper() {
        if case .running = whisper { return }
        if whisperReady { whisper = .done; return }
        let file = whisperFile
        let name = file.lastPathComponent
        whisper = .running(stage: "Downloading", fraction: 0)
        Task {
            do {
                let url = URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/\(name)")!
                let tmp = try await Downloader.fetch(url) { [weak self] f in
                    Task { @MainActor in self?.whisper = .running(stage: "Downloading", fraction: f) }
                }
                if let sum = Self.whisperSums[name] {
                    whisper = .running(stage: "Checking", fraction: 1)
                    let got = try await Task.detached { try Downloader.sha256(tmp) }.value
                    guard got == sum else {
                        try? FileManager.default.removeItem(at: tmp)
                        throw VoiceDownload.Failure("The download didn't match: try again.")
                    }
                }
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? FileManager.default.removeItem(at: file)
                try FileManager.default.moveItem(at: tmp, to: file)
                whisper = .done
            } catch {
                whisper = .failed((error as? VoiceDownload.Failure)?.message ?? "The download stopped: \(error.localizedDescription)")
            }
        }
    }

    // MARK: The crew's web browser (Playwright's headless Chromium, the same one the engine uses)

    private static var browserCache: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/ms-playwright")
    }

    var browserReady: Bool {
        ((try? FileManager.default.contentsOfDirectory(atPath: Self.browserCache.path)) ?? []).contains { $0.hasPrefix("chromium_headless_shell-") }
    }

    func startBrowser() {
        if case .running = browser { return }
        if browserReady { browser = .done; return }
        browser = .running(stage: "Downloading", fraction: 0)
        let cli = Locations.engine.appendingPathComponent("node_modules/playwright-core/cli.js")
        let node = Locations.bundledTool("node")
        Task.detached {
            let p = Process()
            if let node {
                p.executableURL = node
                p.arguments = [cli.path, "install", "--only-shell", "chromium"]
            } else {
                p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                p.arguments = ["node", cli.path, "install", "--only-shell", "chromium"]
            }
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = Locations.path(env["PATH"])
            p.environment = env
            let out = Pipe()
            p.standardOutput = out
            p.standardError = out
            // Playwright prints "|■■■■      |  40% of 91.1 MiB": the last percentage seen is the progress.
            out.fileHandleForReading.readabilityHandler = { h in
                let text = String(decoding: h.availableData, as: UTF8.self)
                guard let m = text.matches(of: #/(\d{1,3})%/#).last, let pct = Double(m.1) else { return }
                Task { @MainActor in
                    if case .running = SetupTasks.shared.browser { SetupTasks.shared.browser = .running(stage: "Downloading", fraction: min(pct / 100, 0.99)) }
                }
            }
            do {
                try p.run()
                p.waitUntilExit()
            } catch {}
            out.fileHandleForReading.readabilityHandler = nil
            let ok = p.terminationStatus == 0
            await MainActor.run {
                SetupTasks.shared.browser = ok && SetupTasks.shared.browserReady ? .done : .failed("The browser download stopped. Check the internet connection and try again.")
            }
        }
    }
}

/// A file download with progress, to a temporary file the caller moves into place.
final class Downloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let progress: @Sendable (Double) -> Void
    private var done: CheckedContinuation<URL, Error>?

    private init(progress: @escaping @Sendable (Double) -> Void) { self.progress = progress }

    static func fetch(_ url: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let d = Downloader(progress: progress)
        let session = URLSession(configuration: .default, delegate: d, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await withCheckedThrowingContinuation { c in
            d.done = c
            session.downloadTask(with: url).resume()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesExpectedToWrite > 0 { progress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The file is gone once this returns: keep it.
        let keep = FileManager.default.temporaryDirectory.appendingPathComponent("genesis-\(UUID().uuidString)")
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        do {
            guard status == 200 else { throw VoiceDownload.Failure("The server said \(status).") }
            try FileManager.default.moveItem(at: location, to: keep)
            done?.resume(returning: keep)
        } catch {
            done?.resume(throwing: error)
        }
        done = nil
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { done?.resume(throwing: error); done = nil }
    }

    /// The file's SHA-256, in hex.
    static func sha256(_ file: URL) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/shasum")
        p.arguments = ["-a", "256", file.path]
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        p.waitUntilExit()
        return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: " ").first.map(String.init) ?? ""
    }
}
