import Foundation

/// Where Genesis's engine and the user's data live.
///
/// - From source (mac/build.sh, --open or --install): both are the repo folder, recorded in Info.plist as GenesisRoot
///   (or GENESIS_ROOT). The engine runs with the Mac's own Node and tsx.
/// - The download (mac/build.sh --package): the engine ships inside the app (Contents/Resources/engine: its own Node,
///   the bundled engine, the Claude Agent SDK, uv and the voice server's script), and the user's settings and data live
///   in ~/Library/Application Support/Genesis (or GENESIS_HOME, for testing).
enum Locations {
    /// The engine shipped inside the app, if this is the download.
    static let bundledEngine: URL? = {
        guard ProcessInfo.processInfo.environment["GENESIS_ROOT"] == nil,
              Bundle.main.object(forInfoDictionaryKey: "GenesisRoot") == nil,
              let dir = Bundle.main.resourceURL?.appendingPathComponent("engine"),
              FileManager.default.fileExists(atPath: dir.appendingPathComponent("dist/core.js").path)
        else { return nil }
        return dir
    }()

    static var packaged: Bool { bundledEngine != nil }

    /// The engine's folder: where it runs from.
    static let engine: URL = bundledEngine ?? sourceRoot

    /// The user's folder: genesis.config.json, data/, local/ and (in the download) the voice's Python environment.
    static let home: URL = {
        if let env = ProcessInfo.processInfo.environment["GENESIS_HOME"] { return URL(fileURLWithPath: env) }
        guard packaged else { return sourceRoot }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("Genesis")
    }()

    /// The repo, when run from source.
    private static var sourceRoot: URL {
        if let env = ProcessInfo.processInfo.environment["GENESIS_ROOT"] { return URL(fileURLWithPath: env) }
        if let plist = Bundle.main.object(forInfoDictionaryKey: "GenesisRoot") as? String { return URL(fileURLWithPath: plist) }
        return Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
    }

    /// A new download's first launch: make the user's folder and start its settings from the example (a blank Genesis),
    /// before anything reads or writes them. Settings keeps keys it doesn't know, so the example's defaults must be there
    /// first: the engine only copies the example when there's no settings file at all.
    static func prepareHome() {
        let fm = FileManager.default
        try? fm.createDirectory(at: home.appendingPathComponent("data"), withIntermediateDirectories: true)
        let config = home.appendingPathComponent("genesis.config.json")
        let example = engine.appendingPathComponent("genesis.config.example.json")
        if !fm.fileExists(atPath: config.path), fm.fileExists(atPath: example.path) {
            try? fm.copyItem(at: example, to: config)
        }
    }

    /// Opened straight from the disk image or Downloads, macOS runs the app from a hidden read-only copy (App
    /// Translocation): it can't clear its own download mark or keep its permissions. It has to be in Applications.
    static var translocated: Bool { Bundle.main.bundlePath.contains("/AppTranslocation/") }

    /// A friend's download isn't notarized: they open it once past Gatekeeper (Open Anyway), but the programs inside it
    /// (Node, uv, whisper-server, ffmpeg) still carry the "downloaded from the internet" mark, and macOS would block each
    /// one as it starts. Once the app itself is open, it clears that mark from its own folder.
    static func clearQuarantine() {
        guard packaged, !translocated else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        p.arguments = ["-dr", "com.apple.quarantine", Bundle.main.bundlePath]
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
    }

    /// A tool shipped with the engine (node, uv), or nil when run from source.
    static func bundledTool(_ name: String) -> URL? {
        guard let dir = bundledEngine else { return nil }
        let url = dir.appendingPathComponent("bin/\(name)")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    /// The Claude Code binary that comes with the Agent SDK: the same one the engine uses, so its sign-in check matches.
    static var sdkClaude: URL? {
        let url = engine.appendingPathComponent("node_modules/@anthropic-ai/claude-agent-sdk-darwin-arm64/claude")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    /// The environment Claude's tool runs in (the engine, setup's sign-in and its check): never an API key from the
    /// shell, and in the download a Claude settings folder of Genesis's own, so only the sign-in made in setup is used,
    /// never a Claude sign-in that's elsewhere on the Mac.
    static func claudeEnvironment(_ base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env = base
        env.removeValue(forKey: "ANTHROPIC_API_KEY")
        if packaged { env["CLAUDE_CONFIG_DIR"] = home.appendingPathComponent("claude").path }
        env["PATH"] = path(env["PATH"])
        return env
    }

    /// The PATH the engine and helper processes get: shipped tools first, then Homebrew and ~/.local/bin (for the optional
    /// extras such as whisper-server and ffmpeg), then the system's.
    static func path(_ existing: String?) -> String {
        var dirs: [String] = []
        if let engine = bundledEngine { dirs.append(engine.appendingPathComponent("bin").path) }
        // Testing the download as if on a clean Mac: none of this Mac's own tools (Homebrew, Node, uv, claude).
        if ProcessInfo.processInfo.environment["GENESIS_BARE_PATH"] == "1" { return (dirs + ["/usr/bin:/bin:/usr/sbin:/sbin"]).joined(separator: ":") }
        dirs += ["/opt/homebrew/bin", "/usr/local/bin", "\(NSHomeDirectory())/.local/bin", existing ?? "/usr/bin:/bin"]
        return dirs.joined(separator: ":")
    }
}
