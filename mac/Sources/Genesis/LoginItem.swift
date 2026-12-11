import AppKit
import ServiceManagement

/// Genesis's launchd job (Contents/Library/LaunchAgents/<bundle id>.agent.plist, written by mac/build.sh): starts it at login and
/// relaunches it if it ever crashes. A normal Quit is a clean exit, so it stays quit.
@MainActor
enum LoginItem {
    /// The app's identity (mac/build.sh: GENESIS_BUNDLE_ID) plus ".agent".
    static let label = (Bundle.main.bundleIdentifier ?? "local.genesis.app") + ".agent"
    private static let agent = SMAppService.agent(plistName: "\(label).plist")

    static var enabled: Bool { agent.status == .enabled }
    static var needsApproval: Bool { agent.status == .requiresApproval }

    /// This copy is the one launchd started (rather than one opened by hand).
    static var launchedByLaunchd: Bool {
        ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == label
    }

    static var installed: Bool { Bundle.main.bundlePath.hasPrefix("/Applications/") }

    /// First run from /Applications: turn it on, so Genesis is always there. (Development builds elsewhere don't.)
    static func setUpOnFirstRun() {
        guard installed, !UserDefaults.standard.bool(forKey: "loginItemConfigured") else { return }
        UserDefaults.standard.set(true, forKey: "loginItemConfigured")
        try? SMAppService.mainApp.unregister() // the older plain login item, if it was ever on
        try? agent.register()
    }

    static func set(_ on: Bool) throws {
        UserDefaults.standard.set(true, forKey: "loginItemConfigured")
        if on {
            try? SMAppService.mainApp.unregister()
            try agent.register()
        } else {
            // Unregistering stops the job, which would quit this very app if launchd started it:
            // reopen it just after, as an ordinary (unmanaged) copy.
            if launchedByLaunchd {
                let path = Bundle.main.bundlePath
                let reopen = Process()
                reopen.executableURL = URL(fileURLWithPath: "/bin/sh")
                reopen.arguments = ["-c", "sleep 1.5; /usr/bin/open \"\(path)\""]
                try? reopen.run()
            }
            try agent.unregister()
        }
    }
}
