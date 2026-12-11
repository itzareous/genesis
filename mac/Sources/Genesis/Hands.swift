import AppKit
import ApplicationServices
import SwiftUI

/// Genesis's hands. A small cluster of its dots flies from the sphere to where it's about to act, settles,
/// pulses as it presses, and then the real click (or typing, or keys) happens. Needs Accessibility permission.
@MainActor
final class Hands {
    private let pointer = Pointer()
    private var overlay: NSPanel?

    /// Every event Genesis posts carries this, so your own mouse and keyboard can be told apart from its hands.
    nonisolated static let marker: Int64 = 0x47_45_4E_45 // "GENE"
    /// The last time you (not Genesis or a crew member) moved the mouse, clicked, scrolled or typed.
    static var lastOwnerInput = Date()
    private static var monitors: [Any] = []

    /// Watch for your own input (everywhere), skipping what Genesis's hands post. A crew member may only use the
    /// screen once you've been away a while, and gives it back as soon as you're here.
    static func watchOwner() {
        guard monitors.isEmpty else { return }
        let kinds: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown, .leftMouseDragged]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: kinds, handler: { event in
            if event.cgEvent?.getIntegerValueField(.eventSourceUserData) == marker { return }
            Hands.lastOwnerInput = Date()
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: kinds, handler: { event in
            if event.cgEvent?.getIntegerValueField(.eventSourceUserData) != marker { Hands.lastOwnerInput = Date() }
            return event
        }) { monitors.append(m) }
    }

    /// Who the dots belong to while they act: nil for Genesis, a crew member's name (shown under the dots) otherwise.
    var who: String? {
        get { pointer.label }
        set { pointer.label = newValue }
    }

    /// Accessibility lets Genesis post clicks and keystrokes. Asks macOS to prompt if it isn't granted yet.
    static func allowed(prompt: Bool) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: prompt] as CFDictionary)
    }

    /// Fly the dots to `target` (global CoreGraphics point, top-left origin) from `from`.
    func fly(from: CGPoint, to target: CGPoint) async {
        show()
        let distance = hypot(target.x - from.x, target.y - from.y)
        let duration = min(0.9, max(0.35, Double(distance) / 1800))
        pointer.move(from: local(from), to: local(target), duration: duration)
        try? await Task.sleep(for: .seconds(duration + 0.05))
    }

    func press() async {
        pointer.pulse()
        try? await Task.sleep(for: .milliseconds(140))
    }

    /// Fade the pointer out a moment after the last action.
    func rest() {
        pointer.fade()
    }

    // MARK: Real input

    static func click(at p: CGPoint, right: Bool = false, count: Int = 1) {
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.markedPost()
        let (downType, upType, button): (CGEventType, CGEventType, CGMouseButton) =
            right ? (.rightMouseDown, .rightMouseUp, .right) : (.leftMouseDown, .leftMouseUp, .left)
        for i in 1...max(1, count) {
            for type in [downType, upType] {
                let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: button)
                e?.setIntegerValueField(.mouseEventClickState, value: Int64(i))
                e?.markedPost()
            }
        }
    }

    /// Type like a keyboard: each character as a real key press (with Shift for capitals), carrying the exact character too.
    /// Apps that read key codes (Figma, Electron, terminals) and apps that read characters both get the right thing.
    static func type(_ text: String) {
        for ch in text {
            let s = String(ch)
            var code: CGKeyCode = 0
            var flags: CGEventFlags = []
            if s == "\n" { code = 36 } else if s == "\t" { code = 48 } else if s == " " { code = 49 }
            else if let c = keyCodes[s] { code = c }
            else if let c = keyCodes[s.lowercased()], s != s.lowercased() { code = c; flags.insert(.maskShift) }
            let units = Array(s.utf16)
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
                e?.flags = flags // always explicit: otherwise a key inherits whatever modifier state is lying around
                if code != 36 && code != 48 { e?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units) }
                e?.markedPost()
            }
            usleep(4_000)
        }
        clearModifiers()
    }

    /// A key or shortcut like "return", "cmd+t", "cmd+shift+4", "escape".
    static func press(_ combo: String) -> Bool {
        var flags: CGEventFlags = []
        var code: CGKeyCode?
        for part in combo.lowercased().split(separator: "+").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            switch part {
            case "cmd", "command", "⌘": flags.insert(.maskCommand)
            case "shift", "⇧": flags.insert(.maskShift)
            case "opt", "option", "alt", "⌥": flags.insert(.maskAlternate)
            case "ctrl", "control", "⌃": flags.insert(.maskControl)
            case "fn": flags.insert(.maskSecondaryFn)
            default: code = keyCodes[part]
            }
        }
        guard let code else { return false }
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
            e?.flags = flags
            e?.markedPost()
        }
        if !flags.isEmpty { clearModifiers() }
        return true
    }

    /// A key posted with ⌘/⇧/⌥/⌃ on it leaves that modifier registered as held (macOS 27), so everything typed
    /// next, by Genesis or by you, would act as a shortcut. Say "nothing held" afterwards, as letting go would.
    static func clearModifiers() {
        guard let e = CGEvent(source: nil) else { return }
        e.type = .flagsChanged
        e.flags = []
        e.markedPost()
    }

    static func scroll(dx: Int, dy: Int, at p: CGPoint?) {
        if let p { CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.markedPost() }
        CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(-dy), wheel2: Int32(-dx), wheel3: 0)?
            .markedPost()
    }

    private static let keyCodes: [String: CGKeyCode] = {
        var map: [String: CGKeyCode] = [
            "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51, "escape": 53, "esc": 53,
            "forwarddelete": 117, "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
            "left": 123, "right": 124, "down": 125, "up": 126,
            "-": 27, "=": 24, "[": 33, "]": 30, ";": 41, "'": 39, ",": 43, ".": 47, "/": 44, "\\": 42, "`": 50,
        ]
        let letters: [(String, CGKeyCode)] = [("a", 0), ("s", 1), ("d", 2), ("f", 3), ("h", 4), ("g", 5), ("z", 6), ("x", 7),
            ("c", 8), ("v", 9), ("b", 11), ("q", 12), ("w", 13), ("e", 14), ("r", 15), ("y", 16), ("t", 17), ("o", 31),
            ("u", 32), ("i", 34), ("p", 35), ("l", 37), ("j", 38), ("k", 40), ("n", 45), ("m", 46)]
        let digits: [(String, CGKeyCode)] = [("1", 18), ("2", 19), ("3", 20), ("4", 21), ("5", 23), ("6", 22), ("7", 26),
            ("8", 28), ("9", 25), ("0", 29)]
        for (k, v) in letters + digits { map[k] = v }
        return map
    }()

    // MARK: Overlay

    private func show() {
        guard let screen = NSScreen.screens.first else { return }
        if overlay == nil {
            let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true // clicks go through to whatever Genesis is pressing
            panel.level = .screenSaver
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            panel.contentView = NSHostingView(rootView: PointerView(pointer: pointer))
            overlay = panel
        }
        overlay?.setFrame(screen.frame, display: false)
        overlay?.orderFrontRegardless()
    }

    /// Global CoreGraphics point → the overlay's own coordinates (top-left origin, main display).
    private func local(_ p: CGPoint) -> CGPoint {
        let main = CGDisplayBounds(CGMainDisplayID())
        return CGPoint(x: p.x - main.minX, y: p.y - main.minY)
    }
}

extension CGEvent {
    /// Post it as Genesis's own (marked, so it isn't mistaken for you being at the Mac).
    func markedPost() {
        setIntegerValueField(.eventSourceUserData, value: Hands.marker)
        post(tap: .cghidEventTap)
    }
}

/// Where the pointer is and what it's doing; the view draws it from these, frame by frame.
@MainActor @Observable
final class Pointer {
    /// A crew member's name while it's the one using the screen (its dots are tinted, with the name underneath).
    var label: String?
    var from = CGPoint.zero
    var to = CGPoint.zero
    var moveStart = Date.distantPast
    var moveDuration: TimeInterval = 0.5
    var pulseAt = Date.distantPast
    var fadeAt = Date.distantFuture
    var shownAt = Date.distantPast

    func move(from: CGPoint, to: CGPoint, duration: TimeInterval) {
        let now = Date()
        if fadeAt < now { shownAt = now } // coming back after fading out
        self.from = fadeAt < now ? from : position(at: now)
        self.to = to
        moveStart = now
        moveDuration = duration
        fadeAt = .distantFuture
    }

    func pulse() { pulseAt = Date() }
    func fade() { fadeAt = Date().addingTimeInterval(1.2) }

    func position(at t: Date) -> CGPoint {
        let k = max(0, min(1, t.timeIntervalSince(moveStart) / moveDuration))
        let e = k < 0.5 ? 4 * k * k * k : 1 - pow(-2 * k + 2, 3) / 2 // ease in-out
        return CGPoint(x: from.x + (to.x - from.x) * e, y: from.y + (to.y - from.y) * e)
    }
}

/// A tight swirl of dots: spread out while flying, gathered into a point when it arrives, a ring when it presses.
private struct PointerView: View {
    let pointer: Pointer
    private static let seeds: [(Double, Double, Double)] = (0..<46).map { _ in
        (Double.random(in: 0...1), Double.random(in: 0...(2 * .pi)), Double.random(in: 0.6...1.4))
    }

    var body: some View {
        TimelineView(.animation) { timeline in
            Canvas { ctx, _ in
                let now = timeline.date
                let fade = now > pointer.fadeAt ? max(0, 1 - now.timeIntervalSince(pointer.fadeAt) / 0.5) : 1
                guard fade > 0, now > pointer.shownAt else { return }
                let p = pointer.position(at: now)
                let travel = max(0, min(1, now.timeIntervalSince(pointer.moveStart) / pointer.moveDuration))
                let flying = travel < 1 ? sin(travel * .pi) : 0
                let since = now.timeIntervalSince(pointer.pulseAt)
                let press = since < 0.45 ? sin(since / 0.45 * .pi) : 0
                let t = now.timeIntervalSinceReferenceDate
                for (r, a, s) in Self.seeds {
                    let radius = 3 + r * 9 + flying * 22 + press * 14
                    let angle = a + t * (1.5 + s)
                    let x = p.x + cos(angle) * radius
                    let y = p.y + sin(angle) * radius
                    let size = 1.6 * s + (r < 0.25 ? 1 : 0)
                    let rect = CGRect(x: x - size, y: y - size, width: size * 2, height: size * 2)
                    // White dots (a crew member's are blue-white, like its dots on the Crew page) with a dark edge so the
                    // pointer reads on any background.
                    ctx.fill(Path(ellipseIn: rect.insetBy(dx: -0.8, dy: -0.8)), with: .color(.black.opacity(0.45 * fade)))
                    let dot: Color = pointer.label == nil ? .white : Color(red: 0.72 + 0.28 * (1 - r), green: 0.86, blue: 1.0)
                    ctx.fill(Path(ellipseIn: rect), with: .color(dot.opacity((0.65 + 0.35 * (1 - r)) * fade)))
                }
                // Which crew member this is, just under its dots.
                if let label = pointer.label {
                    let text = ctx.resolve(Text(label).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white))
                    let size = text.measure(in: CGSize(width: 400, height: 40))
                    let box = CGRect(x: p.x - size.width / 2 - 9, y: p.y + 26, width: size.width + 18, height: size.height + 8)
                    ctx.fill(Path(roundedRect: box, cornerRadius: box.height / 2), with: .color(.black.opacity(0.72 * fade)))
                    ctx.draw(text, at: CGPoint(x: box.midX, y: box.midY))
                }
            }
        }
        .ignoresSafeArea()
    }
}

private extension String {
    func chunked(_ size: Int) -> [String] {
        var out: [String] = []
        var i = startIndex
        while i < endIndex {
            let j = index(i, offsetBy: size, limitedBy: endIndex) ?? endIndex
            out.append(String(self[i..<j]))
            i = j
        }
        return out
    }
}
