import Foundation
import Observation

/// "Sign in with Claude" in the download: `claude auth login --console`, run by Claude's own tool (the one inside the
/// Agent SDK) in Genesis's Claude settings folder. The browser opens on the Claude Console sign-in and usage goes on the
/// user's Console account. Anthropic doesn't allow apps built on the Agent SDK to offer claude.ai (subscription) sign-in,
/// so the download only ever does this Console one. Run from source, Genesis uses the developer's own sign-in.
@MainActor @Observable
final class ClaudeLogin {
    static let shared = ClaudeLogin()

    enum State: Equatable { case idle, waiting, done, failed(String) }
    var state: State = .idle
    /// The sign-in page, for when the browser didn't open or was closed.
    var page: URL?

    private var process: Process?
    private var input: FileHandle?

    func start() {
        if state == .waiting { return }
        guard let claude = Locations.sdkClaude else {
            state = .failed("Claude's sign-in tool is missing from Genesis: download Genesis again.")
            return
        }
        state = .waiting
        page = nil
        let p = Process()
        p.executableURL = claude
        p.arguments = ["auth", "login", "--console"]
        p.environment = Locations.claudeEnvironment()
        let out = Pipe()
        let inp = Pipe()
        p.standardOutput = out
        p.standardError = out
        p.standardInput = inp // kept open: the page's code, if it shows one, goes in here
        out.fileHandleForReading.readabilityHandler = { h in
            let text = String(decoding: h.availableData, as: UTF8.self)
            guard let m = text.firstMatch(of: #/https://\S+/#), let url = URL(string: String(m.0)) else { return }
            Task { @MainActor in ClaudeLogin.shared.page = url }
        }
        p.terminationHandler = { ended in
            out.fileHandleForReading.readabilityHandler = nil
            let ok = ended.terminationStatus == 0
            Task { @MainActor in
                let me = ClaudeLogin.shared
                guard me.process === ended else { return } // cancelled
                me.process = nil
                me.input = nil
                me.state = ok ? .done : .failed("The sign-in didn't finish. Try again.")
            }
        }
        do {
            try p.run()
            process = p
            input = inp.fileHandleForWriting
        } catch {
            state = .failed("Couldn't start the sign-in: \(error.localizedDescription)")
        }
    }

    /// The code the sign-in page shows when it can't hand the sign-in back to Genesis by itself.
    func send(code: String) {
        let c = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !c.isEmpty else { return }
        try? input?.write(contentsOf: Data((c + "\n").utf8))
    }

    func cancel() {
        let p = process
        process = nil
        input = nil
        p?.terminate()
        state = .idle
    }
}
