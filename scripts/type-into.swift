import AppKit
import ApplicationServices

// type_into test driver: runs the app's own Elements/Hands code from a background accessory process, which is what
// Genesis is when a Telegram message asks it to type. Built and run by scripts/type-into-test.sh.
@main struct T {
    @MainActor static func main() async {
        let a = CommandLine.arguments
        NSApplication.shared.setActivationPolicy(.accessory)
        func say(_ s: String) { print(s); fflush(stdout) }
        let el = Elements()
        switch a[1] {
        case "new":
            guard el.target(app: "Terminal", window: a[2]) else { say("NO WINDOW"); exit(2) }
            let r = await el.typeInto(a[3], submit: true)
            say(r ?? "OK")
        case "nosubmit":
            guard el.target(app: "Terminal", window: a[2]) else { say("NO WINDOW"); exit(2) }
            let r = await el.typeInto(a[3], submit: false)
            say(r ?? "OK")
        case "focus": // give the window the keyboard the way type_into does, then type nothing
            guard el.target(app: "Terminal", window: a[2]) else { say("NO WINDOW"); exit(2) }
            say(await el.focusForTyping() ? "FOCUSED" : "NOT FOCUSED")
        case "old":
            guard el.target(app: "Terminal", window: a[2]) else { say("NO WINDOW"); exit(2) }
            await el.bringToFront()
            try? await Task.sleep(for: .milliseconds(200))
            Hands.type(a[3])
            try? await Task.sleep(for: .milliseconds(150))
            _ = Hands.press("return")
            say("OLD SENT")
        case "read":
            print(el.readText(app: a[2], window: a.count > 3 ? a[3] : nil))
        case "front":
            let w = NSWorkspace.shared
            print(w.frontmostApplication?.localizedName ?? "?")
        default: break
        }
    }
}
