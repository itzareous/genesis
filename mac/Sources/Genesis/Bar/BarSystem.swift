import AppKit

/// Mac controls: volume, music, appearance, lock, sleep, Trash.
@MainActor
final class BarSystem: BarProvider {
    private weak var bar: BarModel?

    init(bar: BarModel) { self.bar = bar }

    private struct Control {
        let id: String, title: String, words: [String], symbol: String, tint: BarTint
        var keepsOpen = false, destructive = false
        let run: () -> Void
    }

    private lazy var controls: [Control] = [
        Control(id: "volup", title: "Volume Up", words: ["louder", "sound up"], symbol: "speaker.wave.3.fill", tint: .gray, keepsOpen: true) { [weak self] in
            Self.script("set volume output volume ((output volume of (get volume settings)) + 10)"); self?.bar?.flash("Volume up")
        },
        Control(id: "voldown", title: "Volume Down", words: ["quieter", "sound down"], symbol: "speaker.wave.1.fill", tint: .gray, keepsOpen: true) { [weak self] in
            Self.script("set volume output volume ((output volume of (get volume settings)) - 10)"); self?.bar?.flash("Volume down")
        },
        Control(id: "mute", title: "Mute / Unmute Sound", words: ["mute sound", "unmute sound", "silence"], symbol: "speaker.slash.fill", tint: .gray) {
            Self.script("set volume output muted not (output muted of (get volume settings))")
        },
        Control(id: "play", title: "Play / Pause", words: ["pause", "play", "music"], symbol: "playpause.fill", tint: .red) { Self.media(16) },
        Control(id: "next", title: "Next Track", words: ["skip", "next song"], symbol: "forward.fill", tint: .red) { Self.media(17) },
        Control(id: "prev", title: "Previous Track", words: ["previous song", "back"], symbol: "backward.fill", tint: .red) { Self.media(18) },
        Control(id: "dark", title: "Toggle Dark Mode", words: ["dark mode", "light mode", "appearance"], symbol: "circle.lefthalf.filled", tint: .purple) {
            Self.script("tell application \"System Events\" to tell appearance preferences to set dark mode to not dark mode")
        },
        Control(id: "lock", title: "Lock Screen", words: ["lock"], symbol: "lock.fill", tint: .gray) { Self.lock() },
        Control(id: "dsleep", title: "Sleep Displays", words: ["screen off", "displays off"], symbol: "display", tint: .gray) { Self.run("/usr/bin/pmset", "displaysleepnow") },
        Control(id: "sleep", title: "Sleep", words: ["sleep mac"], symbol: "moon.fill", tint: .blue) { Self.run("/usr/bin/pmset", "sleepnow") },
        Control(id: "saver", title: "Start Screen Saver", words: ["screensaver"], symbol: "sparkles.tv", tint: .teal) { Self.run("/usr/bin/open", "-a", "ScreenSaverEngine") },
        Control(id: "trash", title: "Empty Trash", words: ["bin"], symbol: "trash.fill", tint: .gray, destructive: true) {
            Self.script("tell application \"Finder\" to empty trash")
        },
        Control(id: "restart", title: "Restart", words: ["reboot"], symbol: "restart", tint: .orange, destructive: true) {
            Self.script("tell application \"System Events\" to restart")
        },
        Control(id: "shutdown", title: "Shut Down", words: ["power off", "turn off"], symbol: "power", tint: .red, destructive: true) {
            Self.script("tell application \"System Events\" to shut down")
        },
    ]

    func items(for q: String) -> [BarItem] {
        var out: [BarItem] = controls.compactMap { c in
            let s = max(barMatch(q, c.title), c.words.map { barMatch(q, $0) }.max() ?? 0)
            guard s >= 55 else { return nil }
            return BarItem(id: "system:\(c.id)", section: "System", title: c.title, kind: "System", icon: .symbol(c.symbol, c.tint),
                           actions: [BarAction(title: c.destructive ? c.title : "Run", symbol: c.symbol, destructive: c.destructive, keepsOpen: c.keepsOpen, run: c.run)],
                           score: s)
        }
        // "volume 30"
        if let m = q.lowercased().wholeMatch(of: #/(?:set\s+)?(?:volume|vol)\s+(?:to\s+)?(\d{1,3})\s*%?/#), let n = Int(m.1), n <= 100 {
            out.insert(BarItem(id: "system:volset", section: "System", title: "Set Volume to \(n)%", kind: "System", icon: .symbol("speaker.wave.2.fill", .gray),
                               actions: [BarAction(title: "Run", symbol: "speaker.wave.2") { Self.script("set volume output volume \(n)") }], score: 99), at: 0)
        }
        return out
    }

    // MARK: Doing it

    private static func run(_ tool: String, _ args: String...) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
    }

    /// AppleScript in its own process, so the bar never waits on it.
    private static func script(_ s: String) { run("/usr/bin/osascript", "-e", s) }

    /// A media key (play 16, next 17, previous 18), as if pressed on the keyboard.
    private static func media(_ key: Int) {
        for down in [true, false] {
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0xA00 : 0xB00)
            let data1 = (key << 16) | ((down ? 0xA : 0xB) << 8)
            NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                               subtype: 8, data1: data1, data2: -1)?.cgEvent?.post(tap: .cghidEventTap)
        }
    }

    /// ⌃⌘Q, the system's own lock shortcut.
    private static func lock() {
        let src = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: 12, keyDown: down)
            e?.flags = [.maskCommand, .maskControl]
            e?.post(tap: .cghidEventTap)
        }
    }
}
