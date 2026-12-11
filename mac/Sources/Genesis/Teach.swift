import AppKit
import ApplicationServices
import Carbon
import SwiftUI

/// Teach by watching: you show Genesis a task once and it becomes a routine you review.
///
/// What's kept, in data/recordings/<id>/ until you save or discard the routine (then it's deleted):
/// - each click: the app, the window's title, and what was clicked (its role and name, from accessibility);
/// - what you type, per field, but never in a password field (macOS marks those as secure: only "[password: not
///   recorded]" is kept, and no screenshot is taken while one has the keyboard);
/// - shortcuts (cmd+c…), keys like Return and Tab, switching apps, scrolling;
/// - a few small screenshots at key moments (at most 15, Genesis's own windows left out).
/// Genesis's own clicks and keys, and anything in Genesis's windows, are left out. It stops by itself at 10 minutes.
/// What you say meanwhile is in the day's transcript already; the engine adds it when it writes the routine.
@MainActor @Observable
final class Teach {
    static let maxSeconds: TimeInterval = 600
    static let maxShots = 15

    private(set) var recording = false
    private(set) var startedAt = Date()
    private(set) var steps = 0

    @ObservationIgnored private var events: [[String: Any]] = []
    @ObservationIgnored private var monitors: [Any] = []
    @ObservationIgnored private var appObserver: Any?
    @ObservationIgnored private var dir: URL?
    @ObservationIgnored private var id = ""
    @ObservationIgnored private var shots = 0
    @ObservationIgnored private var lastShot = Date.distantPast
    @ObservationIgnored private var typing: (field: String, text: String, secure: Bool)?
    @ObservationIgnored private var lastKey = Date.distantPast
    @ObservationIgnored private var flushTask: Task<Void, Never>?
    @ObservationIgnored private var limitTask: Task<Void, Never>?
    @ObservationIgnored private var lastScroll = Date.distantPast
    @ObservationIgnored private var panel: NSPanel?
    /// Called with the finished recording's id and folder (the engine turns it into a draft routine).
    @ObservationIgnored var finished: ((String, URL) -> Void)?

    /// Start watching. Returns why it can't, or nil.
    func start(dataDir: URL) -> String? {
        guard !recording else { return nil }
        guard Hands.allowed(prompt: true) else { return "Genesis needs Accessibility permission to watch what you do." }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        id = "rec-\(stamp)"
        let folder = dataDir.appendingPathComponent("recordings/\(id)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        dir = folder
        events = []
        shots = 0
        steps = 0
        typing = nil
        startedAt = Date()
        recording = true
        note(["type": "start", "app": NSWorkspace.shared.frontmostApplication?.localizedName ?? ""])
        let kinds: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .keyDown, .scrollWheel]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: kinds, handler: { [weak self] e in self?.handle(e) }) { monitors.append(m) }
        appObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let app = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
            guard let name = app?.localizedName, app?.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
            Task { @MainActor in
                self?.flushTyping()
                self?.note(["type": "switch", "app": name])
            }
        }
        limitTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.maxSeconds))
            guard !Task.isCancelled else { return }
            self?.stop()
        }
        showIndicator()
        return nil
    }

    /// Stop and hand the recording over (nothing at all recorded: it's just dropped).
    func stop() {
        guard recording, let dir else { return }
        finishUp()
        note(["type": "stop"])
        let body: [String: Any] = ["id": id, "startedAt": Store.iso.string(from: startedAt), "endedAt": Store.iso.string(from: Date()),
                                   "events": events, "shots": shots]
        if let data = try? JSONSerialization.data(withJSONObject: body, options: [.prettyPrinted]) {
            try? data.write(to: dir.appendingPathComponent("recording.json"))
        }
        if steps == 0 {
            try? FileManager.default.removeItem(at: dir)
            return
        }
        finished?(id, dir)
    }

    /// Stop and throw it away.
    func cancel() {
        guard recording else { return }
        finishUp()
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    private func finishUp() {
        flushTyping()
        recording = false
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors = []
        if let appObserver { NSWorkspace.shared.notificationCenter.removeObserver(appObserver) }
        appObserver = nil
        limitTask?.cancel()
        flushTask?.cancel()
        panel?.orderOut(nil)
    }

    // MARK: What you do

    private func handle(_ e: NSEvent) {
        guard recording else { return }
        if e.cgEvent?.getIntegerValueField(.eventSourceUserData) == Hands.marker { return } // Genesis's own hands
        switch e.type {
        case .leftMouseDown, .rightMouseDown:
            flushTyping()
            click(at: Self.globalPoint(), right: e.type == .rightMouseDown)
        case .keyDown:
            key(e)
        case .scrollWheel:
            guard Date().timeIntervalSince(lastScroll) > 2 else { return } // one note per bout of scrolling
            lastScroll = Date()
            note(["type": "scroll", "app": NSWorkspace.shared.frontmostApplication?.localizedName ?? "", "direction": e.scrollingDeltaY > 0 ? "up" : "down"])
        default:
            break
        }
    }

    private func click(at p: CGPoint, right: Bool) {
        let system = AXUIElementCreateSystemWide()
        var hit: AXUIElement?
        AXUIElementCopyElementAtPosition(system, Float(p.x), Float(p.y), &hit)
        var pid: pid_t = 0
        if let hit { AXUIElementGetPid(hit, &pid) }
        if pid == ProcessInfo.processInfo.processIdentifier || Genesis.insideGenesis(p) { return } // Genesis's own windows
        let app = NSRunningApplication(processIdentifier: pid)?.localizedName ?? NSWorkspace.shared.frontmostApplication?.localizedName ?? ""
        var event: [String: Any] = ["type": right ? "right_click" : "click", "app": app]
        if let hit {
            let role: String = Self.attr(hit, kAXRoleAttribute) ?? ""
            let subrole: String = Self.attr(hit, kAXSubroleAttribute) ?? ""
            event["role"] = (Self.attr(hit, kAXRoleDescriptionAttribute) as String?) ?? role
            let name = [kAXTitleAttribute, kAXDescriptionAttribute, "AXPlaceholderValue", kAXHelpAttribute]
                .lazy.compactMap { (Self.attr(hit, $0) as String?)?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
            if let name { event["name"] = String(name.prefix(120)) }
            if Self.isSecure(role: role, subrole: subrole) { event["password_field"] = true }
            // A button's or link's own text can be its value; a text field's value is what's in it (not kept).
            if name == nil, ["AXButton", "AXLink", "AXMenuItem", "AXStaticText", "AXCell"].contains(role),
               let v: String = Self.attr(hit, kAXValueAttribute) { event["name"] = String(v.prefix(120)) }
            if let window: AXUIElement = Self.attr(hit, kAXWindowAttribute), let title: String = Self.attr(window, kAXTitleAttribute), !title.isEmpty {
                event["window"] = String(title.prefix(120))
            }
        }
        note(event)
        screenshot()
    }

    private func key(_ e: NSEvent) {
        let field = focusedField()
        // A password field has the keyboard: nothing about these keys is kept (not the characters, not shortcuts, not
        // even key names, which would spell it out), only that a password was typed. Checked first, before anything else.
        if field.secure {
            if let current = typing, !current.secure || current.field != field.name { flushTyping() }
            typing = (field.name, "", true)
            flushTask?.cancel()
            flushTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                self?.flushTyping()
            }
            return
        }
        let mods = e.modifierFlags.intersection([.command, .control, .option])
        let special: [UInt16: String] = [36: "Return", 76: "Return", 48: "Tab", 53: "Escape", 51: "Delete", 123: "Left", 124: "Right", 125: "Down", 126: "Up"]
        if !mods.isEmpty || (special[e.keyCode] != nil && e.keyCode != 51) {
            flushTyping()
            var combo: [String] = []
            if mods.contains(.command) { combo.append("cmd") }
            if mods.contains(.control) { combo.append("ctrl") }
            if mods.contains(.option) { combo.append("opt") }
            if e.modifierFlags.contains(.shift), !mods.isEmpty { combo.append("shift") }
            combo.append(special[e.keyCode] ?? (e.charactersIgnoringModifiers ?? "").lowercased())
            // In a password field even a key's name says nothing worth keeping, but Return still marks a step.
            note(["type": "key", "keys": combo.joined(separator: "+"), "app": NSWorkspace.shared.frontmostApplication?.localizedName ?? ""])
            if e.keyCode == 36 || e.keyCode == 76 { screenshot() }
            return
        }
        if let current = typing, current.field != field.name || current.secure != field.secure { flushTyping() }
        var text = typing?.text ?? ""
        if e.keyCode == 51 { text = String(text.dropLast()) } else { text += e.characters ?? "" }
        typing = (field.name, text, false)
        lastKey = Date()
        flushTask?.cancel()
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.flushTyping()
        }
    }

    /// The field with the keyboard: its name, and whether it's a password field. macOS's Secure Input being on (it is
    /// while many password fields have the keyboard) counts as a password field too, whatever accessibility says.
    private func focusedField() -> (name: String, secure: Bool) {
        let system = AXUIElementCreateSystemWide()
        let secureInput = IsSecureEventInputEnabled()
        guard let el: AXUIElement = Self.attr(system, kAXFocusedUIElementAttribute) else { return ("", secureInput) }
        let role: String = Self.attr(el, kAXRoleAttribute) ?? ""
        let subrole: String = Self.attr(el, kAXSubroleAttribute) ?? ""
        let name = [kAXTitleAttribute, kAXDescriptionAttribute, "AXPlaceholderValue"]
            .lazy.compactMap { (Self.attr(el, $0) as String?)?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
            ?? (Self.attr(el, kAXRoleDescriptionAttribute) as String?) ?? role
        return (String(name.prefix(120)), secureInput || Self.isSecure(role: role, subrole: subrole))
    }

    private func flushTyping() {
        flushTask?.cancel()
        guard let t = typing else { return }
        typing = nil
        let app = NSWorkspace.shared.frontmostApplication?.localizedName ?? ""
        if t.secure {
            note(["type": "typed", "field": t.field, "text": "[password: not recorded]", "app": app])
        } else if !t.text.isEmpty {
            note(["type": "typed", "field": t.field, "text": String(t.text.prefix(2000)), "app": app])
        }
    }

    /// A small screenshot now and then (never while a password field has the keyboard).
    private func screenshot() {
        guard let dir, shots < Self.maxShots, Date().timeIntervalSince(lastShot) > 6, !focusedField().secure else { return }
        lastShot = Date()
        shots += 1
        let n = shots
        let url = dir.appendingPathComponent("shot-\(n).jpg")
        let at = events.count - 1
        Task {
            guard (try? await Capture.mainDisplay(to: url)) != nil else { return }
            if at >= 0, at < events.count { events[at]["shot"] = url.lastPathComponent }
        }
    }

    private func note(_ event: [String: Any]) {
        var e = event
        e["t"] = (Date().timeIntervalSince(startedAt) * 10).rounded() / 10
        events.append(e)
        if !["start", "stop"].contains(event["type"] as? String ?? "") { steps += 1 }
    }

    static func isSecure(role: String, subrole: String) -> Bool {
        role == "AXSecureTextField" || subrole == "AXSecureTextField"
    }

    /// Where the mouse is, as a global CoreGraphics point (top-left origin).
    private static func globalPoint() -> CGPoint {
        let p = NSEvent.mouseLocation
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        return CGPoint(x: p.x, y: top - p.y)
    }

    private static func attr<T>(_ el: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &value) == .success, let value else { return nil }
        if T.self == AXUIElement.self, CFGetTypeID(value) == AXUIElementGetTypeID() { return (value as! T) }
        return value as? T
    }

    // MARK: The indicator: you can always see it's watching, and stop it

    private func showIndicator() {
        if panel == nil {
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 46), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.level = .statusBar
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            p.contentView = NSHostingView(rootView: TeachIndicator(teach: self))
            panel = p
        }
        if let screen = NSScreen.main {
            panel?.setFrameOrigin(NSPoint(x: screen.frame.midX - 150, y: screen.visibleFrame.maxY - 58))
        }
        panel?.orderFrontRegardless()
    }
}

/// "● Watching · 1:23 · 4 steps   Stop": always on screen while it records.
private struct TeachIndicator: View {
    let teach: Teach
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { t in
            let secs = Int(t.date.timeIntervalSince(teach.startedAt))
            HStack(spacing: 10) {
                Circle().fill(Color.red).frame(width: 9, height: 9)
                Text("Watching · \(secs / 60):\(String(format: "%02d", secs % 60)) · \(teach.steps) step\(teach.steps == 1 ? "" : "s")")
                    .font(.system(size: 13, weight: .semibold)).monospacedDigit()
                Spacer(minLength: 6)
                Button("Stop") { teach.stop() }
                    .buttonStyle(.plain).font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 12).padding(.vertical, 5)
                    .background(Color.white, in: Capsule()).foregroundStyle(.black)
                    .accessibilityLabel("Stop watching")
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Color(white: 0.12), in: Capsule())
            .foregroundStyle(.white)
            .frame(width: 300, height: 46)
        }
    }
}
