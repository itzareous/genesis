import AppKit
import ApplicationServices

/// The controls on screen, read from macOS accessibility (what VoiceOver sees): buttons, links, fields, tabs…
/// with their names and exact positions. Pressing one by number beats guessing coordinates from a picture.
@MainActor
final class Elements {
    struct Item {
        let ref: AXUIElement
        let role: String
        let label: String
        let frame: CGRect // global CoreGraphics points (top-left origin)
    }

    private(set) var items: [Item] = []
    private(set) var appName = ""
    private var app: NSRunningApplication?
    /// The window being worked in, when one was named (e.g. one Claude Code session among several Terminal windows).
    private var window: AXUIElement?
    /// A window was asked for by title and isn't there: never fall back to whatever happens to be in front.
    private(set) var windowMissing = false

    /// Bring the app being worked on to the front (above the Terminal or whatever covers it), like a person would,
    /// with the named window on top.
    func bringToFront() async {
        guard let app else { return }
        if !app.isActive, let url = app.bundleURL {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: config)
            for _ in 0..<15 where !app.isActive { try? await Task.sleep(for: .milliseconds(60)) }
        }
        if let window {
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(window, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        }
        try? await Task.sleep(for: .milliseconds(150)) // let it draw before anyone looks
    }

    /// The titles of an app's open windows.
    func windowTitles(app name: String?) -> [String] {
        guard let target = pickApp(name) else { return [] }
        let appEl = AXUIElementCreateApplication(target.processIdentifier)
        let windows: [AXUIElement] = Self.attribute(appEl, kAXWindowsAttribute) ?? []
        return windows.map { (Self.attribute($0, kAXTitleAttribute) as String?) ?? "(untitled)" }
    }

    private func pickApp(_ name: String?) -> NSRunningApplication? {
        let ws = NSWorkspace.shared
        let mine = ProcessInfo.processInfo.processIdentifier
        if let name, !name.isEmpty {
            return ws.runningApplications.first { ($0.localizedName ?? "").localizedCaseInsensitiveContains(name) }
        }
        return ws.frontmostApplication.flatMap { $0.processIdentifier == mine ? nil : $0 }
            ?? ws.runningApplications.first { $0.isActive && $0.processIdentifier != mine }
    }

    /// The window to work in: the one whose title contains `title`, or the app's focused window if none was named.
    private func pickWindow(_ appEl: AXUIElement, title: String?) -> AXUIElement? {
        if let title, !title.isEmpty {
            let windows: [AXUIElement] = Self.attribute(appEl, kAXWindowsAttribute) ?? []
            return windows.first { ((Self.attribute($0, kAXTitleAttribute) as String?) ?? "").localizedCaseInsensitiveContains(title) }
        }
        return Self.attribute(appEl, kAXFocusedWindowAttribute) ?? (Self.attribute(appEl, kAXWindowsAttribute) as [AXUIElement]?)?.first
    }

    /// Pick the app and window to work in. False if a named window isn't open.
    @discardableResult
    func target(app name: String?, window title: String?) -> Bool {
        guard let target = pickApp(name) else { app = nil; window = nil; appName = ""; return false }
        app = target
        appName = target.localizedName ?? ""
        window = pickWindow(AXUIElementCreateApplication(target.processIdentifier), title: title)
        windowMissing = (title?.isEmpty == false) && window == nil
        return !windowMissing
    }

    private static let interesting: [String: String] = [
        "AXButton": "button", "AXLink": "link", "AXTextField": "text field", "AXTextArea": "text area",
        "AXSearchField": "search field", "AXCheckBox": "checkbox", "AXRadioButton": "option", "AXPopUpButton": "pop-up",
        "AXMenuButton": "menu button", "AXComboBox": "combo box", "AXTab": "tab", "AXMenuItem": "menu item",
        "AXSlider": "slider", "AXSwitch": "switch", "AXDisclosureTriangle": "disclosure", "AXIncrementor": "stepper",
        "AXSegmentedControl": "segmented control",
    ]

    /// Read the controls in the frontmost app's window (or the named app's, or one named window of it).
    func scan(app name: String?, window title: String? = nil) -> [Item] {
        guard target(app: name, window: title), let target = self.app else { items = []; return [] }
        let app = AXUIElementCreateApplication(target.processIdentifier)
        // Chrome and Electron apps only build their web accessibility tree when asked.
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)

        var roots: [AXUIElement] = []
        if let window { roots.append(window) }
        if let menu: AXUIElement = Self.attribute(app, kAXFocusedUIElementAttribute), Self.role(menu) == "AXMenu" { roots.append(menu) }

        let screen = NSScreen.screens.reduce(CGRect.null) { $0.union(Self.cgFrame($1.frame)) }
        var found: [Item] = []
        var queue = roots.map { ($0, 0) }
        var visited = 0
        let deadline = Date().addingTimeInterval(2.0)
        while !queue.isEmpty, visited < 6000, found.count < 400, Date() < deadline {
            let (el, depth) = queue.removeFirst()
            visited += 1
            let role = Self.role(el)
            if let kind = Self.interesting[role], let frame = Self.frame(el), frame.width > 2, frame.height > 2,
               screen.intersects(frame), Self.enabled(el) {
                let label = Self.label(el)
                if !label.isEmpty || role.contains("Text") || role.contains("Search") {
                    found.append(Item(ref: el, role: kind, label: label, frame: frame))
                }
            }
            if depth < 40, let children: [AXUIElement] = Self.attribute(el, kAXChildrenAttribute) {
                queue += children.map { ($0, depth + 1) }
            }
        }
        items = found
        return found
    }

    /// The words in the app's window, in reading order (a terminal's output, a page's text), last `limit` characters.
    func readText(app name: String?, window title: String? = nil, limit: Int = 6000) -> String {
        _ = scan(app: name, window: title) // picks the app and window (and wakes up Chrome's web tree)
        return windowText(limit: limit)
    }

    /// The text of the window already picked (see readText).
    private func windowText(limit: Int = 6000) -> String {
        guard let window else { return "" }
        var parts: [String] = []
        var queue: [(AXUIElement, Int)] = [(window, 0)]
        var visited = 0
        let deadline = Date().addingTimeInterval(2.0)
        while !queue.isEmpty, visited < 8000, Date() < deadline {
            let (el, depth) = queue.removeFirst()
            visited += 1
            let role = Self.role(el)
            if role == "AXStaticText" || role == "AXTextArea" || role == "AXTextField" || role == "AXHeading" {
                if let v: String = Self.attribute(el, kAXValueAttribute), !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    parts.append(v)
                }
            }
            if depth < 40, let children: [AXUIElement] = Self.attribute(el, kAXChildrenAttribute) {
                queue += children.map { ($0, depth + 1) }
            }
        }
        let text = parts.joined(separator: "\n")
        return text.count > limit ? "…" + String(text.suffix(limit)) : text
    }

    // MARK: Typing into one window

    /// Is the picked window the one keystrokes would go to right now: its app in front, and that window focused?
    /// (Asked of accessibility directly: it's current even while nothing else has run.)
    func isTypingTarget() -> Bool {
        guard let app, let window else { return false }
        let system = AXUIElementCreateSystemWide()
        guard let front: AXUIElement = Self.attribute(system, kAXFocusedApplicationAttribute) else { return false }
        var pid: pid_t = 0
        guard AXUIElementGetPid(front, &pid) == .success, pid == app.processIdentifier else { return false }
        guard let focused: AXUIElement = Self.attribute(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute) else { return false }
        return CFEqual(focused, window)
    }

    /// Make the picked window the one keystrokes go to, and check that it is. macOS can quietly refuse a background
    /// app's request to bring another app forward, and then typing lands in whatever is in front. So: ask, check; ask
    /// the accessibility way, check; last, click the window's title bar like a person would (only if nothing covers it).
    func focusForTyping() async -> Bool {
        guard let app, let window else { return false }
        let appEl = AXUIElementCreateApplication(app.processIdentifier)
        for step in 0..<3 {
            switch step {
            case 0:
                await bringToFront()
            case 1:
                AXUIElementSetAttributeValue(appEl, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
                AXUIElementPerformAction(window, kAXRaiseAction as CFString)
                AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
            default:
                guard let bar = titleBar(of: window), Self.windowOwner(at: bar) == app.processIdentifier else { return false }
                Hands.click(at: bar)
            }
            for _ in 0..<10 {
                if isTypingTarget() { return true }
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
        return false
    }

    /// Type into the picked window, check the words showed up there, and only then press Return (if `submit`).
    /// nil when done; otherwise what went wrong, in plain words.
    func typeInto(_ text: String, submit: Bool) async -> String? {
        guard await focusForTyping() else {
            return "macOS didn't let me bring that window to the front, so I didn't type anything"
        }
        // One line: a newline would press Return part-way through (and send half a prompt).
        let line = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
        let words = Self.letters(line)
        let tail = String(words.suffix(40)), head = String(words.prefix(20))
        let start = Self.letters(windowText())
        let (tailBefore, headBefore) = (Self.occurrences(of: tail, in: start), Self.occurrences(of: head, in: start))
        var shown = false
        for attempt in 0..<2 where !shown {
            if attempt == 1 {
                // Nothing at all landed (not even the start): the keys went somewhere else, e.g. the pointer and keyboard
                // were on another device (Universal Control) or another app grabbed the front. Click the window's title
                // bar like a person would, then type once more. If anything landed, don't: that would type it twice.
                let now = Self.letters(windowText())
                guard Self.occurrences(of: head, in: now) == headBefore, let window, let app,
                      let bar = titleBar(of: window), Self.windowOwner(at: bar) == app.processIdentifier else { break }
                Hands.click(at: bar)
                try? await Task.sleep(for: .milliseconds(250))
                guard isTypingTarget() else { break }
            }
            Hands.type(line)
            for _ in 0..<10 where !shown {
                try? await Task.sleep(for: .milliseconds(150))
                shown = Self.occurrences(of: tail, in: Self.letters(windowText())) > tailBefore
            }
        }
        guard shown else {
            return "I typed it, but it didn't show up in that window, so I didn't press Return: it wasn't sent"
        }
        guard submit else { return nil }
        guard isTypingTarget() else { return "I typed it, but that window lost focus before I could press Return" }
        try? await Task.sleep(for: .milliseconds(120))
        _ = Hands.press("return")
        return nil
    }

    /// Middle of a window's title bar, in global CoreGraphics points.
    private func titleBar(of window: AXUIElement) -> CGPoint? {
        guard let posValue: AXValue = Self.attribute(window, kAXPositionAttribute),
              let sizeValue: AXValue = Self.attribute(window, kAXSizeAttribute) else { return nil }
        var pos = CGPoint.zero, size = CGSize.zero
        AXValueGetValue(posValue, .cgPoint, &pos)
        AXValueGetValue(sizeValue, .cgSize, &size)
        return CGPoint(x: pos.x + size.width / 2, y: pos.y + 12)
    }

    /// Which app's window is on top at a point (normal and floating windows; not the menu bar or Dock).
    private static func windowOwner(at p: CGPoint) -> pid_t? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for info in list { // front to back
            guard let layer = info[kCGWindowLayer as String] as? Int, layer < 20,
                  let b = info[kCGWindowBounds as String] as? [String: CGFloat],
                  CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0).contains(p) else { continue }
            if (info[kCGWindowAlpha as String] as? Double ?? 1) == 0 { continue }
            return info[kCGWindowOwnerPID as String] as? pid_t
        }
        return nil
    }

    /// Letters and digits only, lowercased: a terminal wraps lines and draws borders, so compare just the words.
    private static func letters(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })).lowercased()
    }

    private static func occurrences(of needle: String, in hay: String) -> Int {
        guard !needle.isEmpty else { return 0 }
        return hay.components(separatedBy: needle).count - 1
    }

    /// Activate an element the accessible way; false if it doesn't support pressing.
    func press(_ index: Int) -> Bool {
        guard items.indices.contains(index) else { return false }
        return AXUIElementPerformAction(items[index].ref, kAXPressAction as CFString) == .success
    }

    /// Put text into a field directly; false if the field won't take it (then type instead).
    func setText(_ index: Int, _ text: String) -> Bool {
        guard items.indices.contains(index) else { return false }
        let el = items[index].ref
        AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        return AXUIElementSetAttributeValue(el, kAXValueAttribute as CFString, text as CFString) == .success
    }

    func focus(_ index: Int) {
        guard items.indices.contains(index) else { return }
        AXUIElementSetAttributeValue(items[index].ref, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    }

    // MARK: Accessibility helpers

    private static func attribute<T>(_ el: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &value) == .success else { return nil }
        return value as? T
    }

    private static func role(_ el: AXUIElement) -> String {
        attribute(el, kAXRoleAttribute) ?? ""
    }

    private static func enabled(_ el: AXUIElement) -> Bool {
        (attribute(el, kAXEnabledAttribute) as Bool?) ?? true
    }

    private static func label(_ el: AXUIElement) -> String {
        for key in [kAXTitleAttribute, kAXDescriptionAttribute, "AXPlaceholderValue", kAXValueAttribute, kAXHelpAttribute] {
            if let s: String = attribute(el, key) {
                let clean = s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
                if !clean.isEmpty { return String(clean.prefix(80)) }
            }
        }
        // Buttons often carry their name on a text child.
        if let children: [AXUIElement] = attribute(el, kAXChildrenAttribute) {
            for child in children.prefix(4) where role(child) == "AXStaticText" {
                if let s: String = attribute(child, kAXValueAttribute), !s.isEmpty { return String(s.prefix(80)) }
            }
        }
        return ""
    }

    private static func frame(_ el: AXUIElement) -> CGRect? {
        guard let posValue: AXValue = attribute(el, kAXPositionAttribute),
              let sizeValue: AXValue = attribute(el, kAXSizeAttribute) else { return nil }
        var pos = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(posValue, .cgPoint, &pos)
        AXValueGetValue(sizeValue, .cgSize, &size)
        return CGRect(origin: pos, size: size)
    }

    /// A Cocoa screen frame (bottom-left origin) in CoreGraphics global coordinates (top-left origin).
    private static func cgFrame(_ r: CGRect) -> CGRect {
        let main = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: r.minX, y: main - r.maxY, width: r.width, height: r.height)
    }
}
