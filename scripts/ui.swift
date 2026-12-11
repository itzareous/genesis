// Drive the Genesis dashboard through accessibility, without the mouse: for UI tests.
//   swift scripts/ui.swift dump
//   swift scripts/ui.swift press "New employee"
//   swift scripts/ui.swift type "e.g. Research analyst" "Test writer"   (field by placeholder or label; replaces its text)
//   swift scripts/ui.swift toggle "Read your email"                      (a switch, by its label)
//   swift scripts/ui.swift radio "Every day"                             (a segmented-control option)
import AppKit
import ApplicationServices

let args = Array(CommandLine.arguments.dropFirst())
guard let cmd = args.first else { print("usage: dump | press | type | toggle | radio"); exit(2) }
guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == "Genesis" }) else { print("Genesis isn't running"); exit(1) }
app.activate()
usleep(300_000)
let root = AXUIElementCreateApplication(app.processIdentifier)

func attr(_ e: AXUIElement, _ name: String) -> AnyObject? {
    var v: AnyObject?
    return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
}
func str(_ e: AXUIElement, _ name: String) -> String { (attr(e, name) as? String) ?? "" }
func children(_ e: AXUIElement) -> [AXUIElement] { (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] }

/// The dashboard window (the big one titled Genesis).
let windows = (attr(root, kAXWindowsAttribute) as? [AXUIElement]) ?? []
guard let window = windows.first(where: { str($0, kAXTitleAttribute) == "Genesis" }) else { print("No dashboard window"); exit(1) }

struct Node { let el: AXUIElement; let role: String; let label: String }
func walk(_ e: AXUIElement, _ out: inout [Node], depth: Int = 0) {
    guard depth < 60 else { return }
    let role = str(e, kAXRoleAttribute)
    let label = [str(e, kAXDescriptionAttribute), str(e, kAXTitleAttribute), str(e, kAXPlaceholderValueAttribute)].first { !$0.isEmpty } ?? ""
    out.append(Node(el: e, role: role, label: label))
    for c in children(e) { walk(c, &out, depth: depth + 1) }
}
var nodes: [Node] = []
walk(window, &nodes)

let interactive: Set<String> = ["AXButton", "AXTextField", "AXTextArea", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXIncrementor", "AXMenuButton"]
if cmd == "dump" {
    for n in nodes where interactive.contains(n.role) {
        let value = (attr(n.el, kAXValueAttribute)).map { "  = \($0)" } ?? ""
        print("\(n.role) | \(n.label)\(value)")
    }
    exit(0)
}
guard args.count >= 2 else { print("missing target"); exit(2) }
let target = args[1]
let roles: [String: Set<String>] = ["press": ["AXButton", "AXMenuButton"], "type": ["AXTextField", "AXTextArea"], "toggle": ["AXCheckBox"], "radio": ["AXRadioButton"]]
guard let want = roles[cmd], let node = nodes.first(where: { want.contains($0.role) && $0.label == target }) else {
    print("NOT FOUND: \(cmd) \(target)")
    exit(1)
}

/// Keys go to Genesis only (posted to its process), never wherever the owner is typing.
func key(_ code: CGKeyCode, flags: CGEventFlags = [], text: String? = nil) {
    for down in [true, false] {
        guard let ev = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { continue }
        ev.flags = flags
        if let text { ev.keyboardSetUnicodeString(stringLength: text.utf16.count, unicodeString: Array(text.utf16)) }
        ev.postToPid(app.processIdentifier)
        usleep(4_000)
    }
}

switch cmd {
case "type":
    AXUIElementSetAttributeValue(node.el, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    usleep(200_000)
    key(0, flags: .maskCommand) // ⌘A: replace what's there
    for ch in args.count > 2 ? args[2] : "" { key(0, text: String(ch)) }
    usleep(200_000)
    print("typed into \(target)")
default:
    let r = AXUIElementPerformAction(node.el, kAXPressAction as CFString)
    print(r == .success ? "\(cmd) \(target)" : "FAILED \(cmd) \(target): \(r.rawValue)")
}
