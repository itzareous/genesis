import AppKit

/// Dictate with a key on its own (Control by default; Fn, Right Option or Right Command in the dashboard), in one of two
/// ways (dashboard → Dictation → Settings):
/// - hold: hold the key and talk; let go to put the words where you're typing (like Typeless).
/// - tap: tap the key to start, talk with your hands free, tap it again to put the words in. Esc throws it away.
/// The key with another key, another modifier or a click is still an ordinary shortcut: dictation then doesn't start
/// (and, holding, is dropped if it already had). Global key monitoring needs Accessibility, which Genesis already has.
@MainActor
final class DictationKey {
    var onStart: (() -> Void)?
    var onFinish: (() -> Void)?
    var onCancel: (() -> Void)?

    /// The keys you can hold to dictate (genesis.config.json → dictation.key).
    enum Key: String, CaseIterable, Identifiable {
        case control, fn, rightOption, rightCommand
        var id: String { rawValue }
        var label: String {
            switch self {
            case .control: "Control (either side)"
            case .fn: "Fn / Globe"
            case .rightOption: "Right Option"
            case .rightCommand: "Right Command"
            }
        }
        var short: String {
            switch self {
            case .control: "Control"
            case .fn: "Fn"
            case .rightOption: "Right Option"
            case .rightCommand: "Right Command"
            }
        }
        fileprivate var flag: NSEvent.ModifierFlags {
            switch self {
            case .control: .control
            case .fn: .function
            case .rightOption: .option
            case .rightCommand: .command
            }
        }
        /// Which physical key (nil = either side).
        fileprivate var keyCode: UInt16? {
            switch self {
            case .rightOption: 61
            case .rightCommand: 54
            default: nil
            }
        }
    }
    /// Hold the key while you talk, or tap it to start and tap again to finish (genesis.config.json → dictation.mode).
    enum Mode: String, CaseIterable, Identifiable {
        case hold, tap
        var id: String { rawValue }
        var label: String {
            switch self {
            case .hold: "Hold to talk"
            case .tap: "Tap to start, tap to finish"
            }
        }
    }
    var key: Key = .control
    var mode: Mode = .hold {
        didSet { if mode != oldValue { reset() } }
    }
    var enabled = true

    /// How long Control has to be held alone before it counts as dictation (a quick tap does nothing).
    static let holdDelay: Duration = .milliseconds(250)
    /// Tapping: the key let go within this long, with nothing else pressed meanwhile, is a tap.
    static let tapMax: TimeInterval = 0.5

    private var monitors: [Any] = []
    private var pending: Task<Void, Never>?
    private var active = false
    /// Tapping: when the key went down on its own (nil once anything else joined in).
    private var downAt: Date?

    func install() {
        guard monitors.isEmpty else { return }
        let others: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: { [weak self] in self?.flagsChanged($0) }) { monitors.append(m) }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: others, handler: { [weak self] in self?.other($0) }) { monitors.append(m) }
        // Global monitors don't see Genesis's own windows: watch those too.
        if let m = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { [weak self] e in self?.flagsChanged(e); return e }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: others, handler: { [weak self] e in self?.other(e); return e }) { monitors.append(m) }
    }

    /// Dictation ended on Genesis's side (words typed in, nothing heard, the mic failed): the next tap starts afresh.
    func ended() {
        active = false
        downAt = nil
    }

    /// The mode changed (or dictation was turned off) mid-way: nothing half-pressed carries over.
    private func reset() {
        pending?.cancel()
        pending = nil
        downAt = nil
        if active {
            active = false
            onCancel?()
        }
    }

    private func flagsChanged(_ e: NSEvent) {
        mode == .tap ? tapFlagsChanged(e) : holdFlagsChanged(e)
    }

    private func other(_ e: NSEvent) {
        mode == .tap ? tapOther(e) : interrupted()
    }

    // MARK: Tap to start, tap to finish

    private func tapFlagsChanged(_ e: NSEvent) {
        let mods = e.modifierFlags.intersection([.control, .command, .option, .shift, .function])
        let flag = key.flag
        if mods == flag && (key.keyCode == nil || e.keyCode == key.keyCode) {
            guard enabled else { return }
            downAt = Date() // went down on its own: a tap if it comes back up soon, with nothing else in between
        } else if !mods.contains(flag) {
            guard let down = downAt else { return }
            downAt = nil
            guard Date().timeIntervalSince(down) <= Self.tapMax else { return } // held, not tapped
            if active {
                active = false
                onFinish?()
            } else if enabled {
                active = true
                onStart?()
            }
        } else {
            downAt = nil // another modifier joined in: it's a shortcut
        }
    }

    /// Tapping: another key or a click while the key is down makes it a shortcut. While dictating, typing and
    /// clicking carry on as normal (your hands are free); only Esc throws the dictation away.
    private func tapOther(_ e: NSEvent) {
        downAt = nil
        if active, e.type == .keyDown, e.keyCode == 53 { // Esc
            active = false
            onCancel?()
        }
    }

    // MARK: Hold to talk

    private func holdFlagsChanged(_ e: NSEvent) {
        let mods = e.modifierFlags.intersection([.control, .command, .option, .shift, .function])
        let flag = key.flag
        if mods == flag && (key.keyCode == nil || e.keyCode == key.keyCode) {
            // The key went down on its own: dictation if it stays that way for a moment.
            guard enabled, pending == nil, !active else { return }
            pending = Task { [weak self] in
                try? await Task.sleep(for: DictationKey.holdDelay)
                guard let self, !Task.isCancelled else { return }
                self.pending = nil
                self.active = true
                self.onStart?()
            }
        } else if !mods.contains(flag) {
            // Let go: the words go in.
            pending?.cancel()
            pending = nil
            if active {
                active = false
                onFinish?()
            }
        } else {
            interrupted() // another modifier joined in: it's a shortcut
        }
    }

    /// Another key or a click while Control is down: it was a shortcut after all.
    private func interrupted() {
        pending?.cancel()
        pending = nil
        if active {
            active = false
            onCancel?()
        }
    }
}

/// Puts dictated text where the cursor is, in whatever app is in front, the way a paste would, then gives the
/// clipboard back as it was.
@MainActor
enum Paster {
    static func insert(_ text: String) async {
        let pb = NSPasteboard.general
        let saved: [NSPasteboardItem] = (pb.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        }
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        // Clipboard managers skip transient items, so dictation doesn't fill their history.
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        pb.writeObjects([item])
        let ours = pb.changeCount
        _ = Hands.press("cmd+v")
        try? await Task.sleep(for: .milliseconds(450)) // let the app read it before it changes back
        guard pb.changeCount == ours else { return } // something else was copied meanwhile: leave that alone
        pb.clearContents()
        if !saved.isEmpty { pb.writeObjects(saved) }
    }
}
