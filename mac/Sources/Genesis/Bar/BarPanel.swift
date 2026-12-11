import AppKit
import SwiftUI

/// A floating panel that takes typing without bringing Genesis to the front (like Spotlight).
final class BarWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Shows and hides the Genesis bar, keeps it sized to what's in it, and handles its keys.
@MainActor
final class BarController: NSObject, NSWindowDelegate {
    /// The one bar, for the menus that open it.
    static weak var shared: BarController?

    let model: BarModel
    private let panel: BarWindow
    private var monitor: Any?
    /// The bar grows and shrinks downwards from here.
    private var top: CGFloat = 0
    private var height: CGFloat = 120
    static let width: CGFloat = 680

    init(model: BarModel) {
        self.model = model
        panel = BarWindow(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 120),
                          styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        panel.isFloatingPanel = true
        panel.level = .modalPanel
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .utilityWindow
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.delegate = self

        // SwiftUI sizes the window to the bar (windowDidResize keeps its top edge where it was).
        let host = NSHostingController(rootView: BarView(model: model))
        host.sizingOptions = [.preferredContentSize]
        host.view.wantsLayer = true
        host.view.layer?.backgroundColor = .clear
        panel.contentViewController = host

        model.close = { [weak self] in self?.hide() }
    }

    var isVisible: Bool { panel.isVisible }

    func toggle() { panel.isVisible ? hide() : show() }

    /// On the screen you're working on, centred, a fifth of the way down.
    func show() {
        model.willOpen()
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        if let f = screen?.visibleFrame {
            top = f.maxY - f.height * 0.2
            panel.setFrame(NSRect(x: f.midX - Self.width / 2, y: top - panel.frame.height, width: Self.width, height: panel.frame.height), display: false)
        }
        panel.makeKeyAndOrderFront(nil)
        if monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] e in
                guard let self, e.window === self.panel else { return e }
                if e.type == .flagsChanged {
                    self.model.commandHeld = e.modifierFlags.contains(.command)
                    return e
                }
                return self.key(e) ? nil : e
            }
        }
    }

    func hide() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        model.showActions = false
        model.commandHeld = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// Clicking anywhere else puts it away, like Spotlight.
    func windowDidResignKey(_ notification: Notification) { hide() }

    /// The bar grows and shrinks downwards: its top edge stays put.
    func windowDidResize(_ notification: Notification) {
        height = panel.frame.height
        guard top > 0, abs(panel.frame.maxY - top) > 0.5 else { return }
        panel.setFrameOrigin(NSPoint(x: panel.frame.minX, y: top - panel.frame.height))
    }

    /// Keys the bar handles itself (true: don't pass it to the text field).
    private func key(_ e: NSEvent) -> Bool {
        let mods = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let cmd = mods.contains(.command)
        let chars = e.charactersIgnoringModifiers?.lowercased() ?? ""
        switch e.keyCode {
        case 53: // esc
            escape()
            return true
        case 126 where !(model.mode == .ask && !model.showActions): // ↑
            model.move(-1)
            return true
        case 125 where !(model.mode == .ask && !model.showActions): // ↓
            model.move(1)
            return true
        case 36, 76: // ↵
            if model.mode == .ask && !model.showActions {
                if cmd { model.genesis.approval != nil ? model.decide("allow") : model.openDashboard(.history) } else { model.sendFollowUp() }
            } else if cmd && model.mode == .search && !model.query.isEmpty && !model.showActions {
                model.ask(model.query) // ⌘↵: ask Genesis whatever's selected
            } else {
                model.runSelected()
            }
            return true
        case 48: // ⇥
            if model.mode == .search && !model.showActions && !model.query.trimmingCharacters(in: .whitespaces).isEmpty { model.ask(model.query) }
            return true
        default:
            break
        }
        guard cmd else { return false }
        if chars == "k" { model.toggleActions(); return true }
        if model.mode == .search, !model.showActions, let n = Int(chars), (1...9).contains(n) { model.runNumber(n); return true }
        if model.mode == .ask {
            if e.keyCode == 51, model.genesis.approval != nil { model.decide("deny"); return true }
            if let a = model.answerActions.first(where: { $0.shortcut?.matches(e) == true }) { model.run(a); return true }
            return false
        }
        if model.shortcut(e) { return true }
        // ⌘W closes, like a window; ⌘C/⌘V/⌘A/⌘X/⌘Z stay with the text field.
        if chars == "w" { hide(); return true }
        return false
    }

    private func escape() {
        if model.showActions { model.showActions = false; return }
        if model.mode == .ask {
            if model.asking { hide() } else { model.backToSearch() } // still answering: put it away, the answer keeps coming
            return
        }
        if !model.query.isEmpty { model.query = ""; return }
        hide()
    }
}
