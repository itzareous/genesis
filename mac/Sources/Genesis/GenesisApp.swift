import AppKit
import Carbon.HIToolbox
import SwiftUI

@main
struct GenesisApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    var body: some Scene {
        Settings { EmptyView() }
    }
}

/// Borderless, transparent, always-on-top panel that can still take keyboard focus for typing.
final class FloatingPanel: NSPanel {
    init(size: NSSize) {
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    }
    override var canBecomeKey: Bool { true }
}

struct RootView: View {
    let model: Genesis
    let focusPanel: () -> Void
    let openDashboard: () -> Void
    let openCrew: () -> Void
    let hideWidget: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            WidgetView(model: model)
                // Click to talk, press and drag to move. While the crew works, its little cluster above the circle is its
                // own target: hovering opens it up, a click opens the Crew page.
                .overlay(DragOrTap(onTap: { model.toggleListening() }, crewActive: model.crewWorking > 0,
                                   onCrewTap: openCrew, onCrewHover: { model.crewHover = $0 },
                                   onHover: { model.widgetHover = $0 }, onClose: hideWidget))
                .contextMenu {
                    Button("Open Dashboard") { openDashboard() }
                    Divider()
                    if model.muted {
                        Button(model.mutedLabel.hasPrefix("until you") ? "Unmute" : "Unmute (muted \(model.mutedLabel))") { model.unmute() }
                    } else {
                        Menu("Mute") {
                            Button("For 1 Hour") { model.mute(minutes: 60) }
                            Button("For the Rest of the Day") { model.mute(restOfDay: true) }
                            Button("Until I Unmute") { model.mute() }
                        }
                    }
                    Divider()
                    Button(model.state == .listening ? "Stop listening" : "Talk  (⌥Space)") { model.toggleListening() }
                    Button("Type to Genesis…  (\(BarPrefs.shared.label))") { BarController.shared?.show() }
                    Button("Stop") { model.stop() }
                    Toggle("Hands-free (say “Genesis…”)", isOn: Binding(get: { model.handsFree }, set: { model.handsFree = $0 }))
                    Divider()
                    Button("New conversation") { model.newConversation() }
                    Button("Hide caption") { model.dismissCaption() }
                    Divider()
                    Button("Quit Genesis") { NSApp.terminate(nil) }
                }
            if model.captionVisible {
                CaptionView(model: model)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            Spacer(minLength: 0)
        }
        .animation(.easeOut(duration: 0.2), value: model.captionVisible)
        .frame(width: 340, height: 560, alignment: .top)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = Genesis()
    private var panel: FloatingPanel!
    private var hotkeys: [Hotkey] = []
    private lazy var store = Store(dataDir: model.root.appendingPathComponent("data"))
    private lazy var employees = EmployeeStore(dataDir: model.root.appendingPathComponent("data"))
    private lazy var projects = ProjectStore(dataDir: model.root.appendingPathComponent("data"))
    private lazy var health = HealthStore(dataDir: model.root.appendingPathComponent("data"))
    private var statusBar: StatusBar?
    private var bar: BarController?
    private var dashboard: NSWindow?
    private var setupWindow: NSWindow?
    private let nav = DashboardNav()
    private lazy var settings = GenesisSettings(root: model.root)

    func applicationDidFinishLaunching(_ notification: Notification) {
        if Locations.translocated {
            // Run from the disk image or Downloads: ask for it to be moved, and stop (nothing works properly from there).
            let alert = NSAlert()
            alert.messageText = "Move Genesis to Applications"
            alert.informativeText = "Drag Genesis from the disk image (or Downloads) into your Applications folder, then open it from there."
            alert.addButton(withTitle: "Quit")
            NSApp.activate()
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        NSApp.setActivationPolicy(.accessory) // no Dock icon: Genesis lives on the desktop

        // One Genesis at a time. launchd's copy (the one that restarts after a crash) takes over from a hand-opened one;
        // opening Genesis while it's already running just leaves the running one in charge.
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .filter { $0 != NSRunningApplication.current }
        if !others.isEmpty {
            if LoginItem.launchedByLaunchd {
                others.forEach { $0.terminate() }
            } else {
                exit(0)
            }
        }
        LoginItem.setUpOnFirstRun()

        // After sleep, audio needs a fresh start.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.didWake() }
        }

        panel = FloatingPanel(size: NSSize(width: 340, height: 560))
        panel.contentView = NSHostingView(rootView: RootView(model: model,
                                                             focusPanel: { [weak self] in self?.focus() },
                                                             openDashboard: { [weak self] in self?.showDashboard() },
                                                             openCrew: { [weak self] in
                                                                 self?.nav.employee = nil; self?.nav.editing = nil; self?.nav.routine = nil
                                                                 self?.showDashboard(.employees)
                                                             },
                                                             hideWidget: { [weak self] in self?.hideWidget() }))
        panel.setFrameAutosaveName("GenesisWidget")
        if !panel.setFrameUsingName("GenesisWidget"), let screen = NSScreen.main {
            let f = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: f.maxX - 360, y: f.maxY - 580))
        }
        panel.orderFrontRegardless()

        if let talk = Hotkey(id: 1, handler: { [weak self] in self?.model.toggleListening() }) { hotkeys.append(talk) }
        // The Genesis bar (docs/launcher): type to Genesis, and quick actions.
        let barModel = BarModel(genesis: model)
        barModel.openDashboard = { [weak self] page in self?.showDashboard(page) }
        barModel.providers = [
            BarGenesis(genesis: model, bar: barModel) { [weak self] page in self?.showDashboard(page) },
            BarCalc(bar: barModel), BarCalendar(bar: barModel), BarApps(), BarFiles(bar: barModel) { [weak barModel] in barModel?.refresh() },
            BarCrew(genesis: model, crew: employees, bar: barModel) { [weak self] page in self?.showDashboard(page) },
            BarClipboard(bar: barModel), BarWeb(), BarSystem(bar: barModel),
        ]
        ClipboardHistory.shared.configure(dataDir: model.root.appendingPathComponent("data"), enabled: settings.barClipboard)
        BarPicks.shared.configure(dataDir: model.root.appendingPathComponent("data"))
        bar = BarController(model: barModel)
        BarController.shared = bar
        // ⌥⇧Space unless changed in Settings › Genesis bar.
        let prefs = BarPrefs.shared
        prefs.customLinks = settings.barLinks
        prefs.onPress = { [weak self] in self?.bar?.toggle() }
        let h = settings.barHotkey
        if h == nil || !prefs.setHotkey(keyCode: h!.key, mods: h!.mods, keyName: h!.name) {
            prefs.setHotkey(keyCode: BarPrefs.defaultKey, mods: BarPrefs.defaultMods, keyName: "Space")
        }
        model.startDictationKey() // hold Control to dictate
        model.startMicWatchdog() // listening restarts itself if the mic ever goes quiet

        statusBar = StatusBar(model: model, actions: .init(
            dashboard: { [weak self] in self?.showDashboard() },
            settings: { [weak self] in self?.showDashboard(.settings) },
            talk: { [weak self] in self?.model.toggleListening() },
            type: { [weak self] in self?.bar?.show() },
            toggleWidget: { [weak self] in
                guard let self else { return }
                if panel.isVisible { hideWidget() } else { showWidget() }
            },
            widgetVisible: { [weak self] in self?.panel.isVisible ?? false }))

        // A new Genesis: setup first. The mic, the screen-recording prompt and the greeting wait until it's done.
        if !settings.setupDone {
            settings.saveSetup() // "not done" on record, so filling in a name doesn't count as an older install
            model.setupPending = true
            Backdrop.mayAsk = false
            showSetup()
        }
        // Teach by watching finished: the engine writes it up, and the dashboard opens on it for you to check.
        model.teach.finished = { [weak self] id, dir in
            guard let self else { return }
            model.recordingFinished(id: id, dir: dir)
            nav.routine = String(id.dropFirst(4)) // "rec-<stamp>" → the routine's id
            nav.editing = nil
            nav.employee = nil
            showDashboard(.employees)
        }
        Locations.clearQuarantine()
        model.startEngine()
        // The download's first launch: fetch the natural voice in the background (progress in setup and Settings → Voice).
        VoiceDownload.shared.start { [weak self] in self?.model.voiceDownloaded() }
    }

    /// First-run setup (also Settings → General → Run setup again, and genesis://setup).
    func showSetup() {
        if let w = setupWindow {
            NSApp.activate()
            w.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 680),
                              styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = "Set up Genesis"
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(white: 0.065, alpha: 1)
        window.contentView = NSHostingView(rootView: SetupView(model: model, settings: settings) { [weak self] _ in
            self?.setupWindow?.close()
        })
        // Closing it (finished, or put off for later): Genesis starts as normal; an unfinished setup opens again next time.
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if self?.model.setupPending == true { self?.model.finishSetup() }
                self?.setupWindow = nil
            }
        }
        window.center()
        setupWindow = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    /// The dashboard: insights, history with references, and memory.
    func showDashboard(_ page: DashboardView.Page? = nil) {
        if let page { nav.page = page }
        if dashboard == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 800),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.title = "Genesis"
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .darkAqua)
            window.backgroundColor = NSColor(white: 0.065, alpha: 1)
            window.minSize = NSSize(width: 960, height: 640)
            window.contentView = NSHostingView(rootView: DashboardView(model: model, store: store, employees: employees, projects: projects, health: health, settings: settings, nav: nav))
            window.setFrameAutosaveName("GenesisDashboard")
            if !window.setFrameUsingName("GenesisDashboard") { window.center() }
            dashboard = window
        }
        store.reload()
        employees.reload()
        NSApp.activate()
        dashboard?.makeKeyAndOrderFront(nil)
    }

    /// genesis://talk, genesis://type, genesis://stop, genesis://ask?q=..., genesis://say?q=... (spoken reply)
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "genesis" {
            let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "q" })?.value ?? ""
            switch url.host {
            case "talk": model.toggleListening()
            case "type": focus(); model.startTyping()
            case "stop": model.stop()
            case "ask": model.submit(text: q)
            case "say": model.submit(text: q, channel: "voice")
            case "dashboard": showDashboard()
            case "test" where url.path == "/stall-mic": model.testStallMic() // checks the mic watchdog: cut the feed, see it recover
            case "test" where url.path == "/voice-volume": model.testVoiceVolume(Float(q) ?? Float(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "v" }?.value ?? "1") ?? 1)
            case "show": // genesis://show?text=31°&icon=rain&progress=60&countdown=10&seconds=6
                var m: [String: Any] = [:]
                for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] {
                    guard let v = item.value else { continue }
                    m[item.name] = ["progress", "countdown", "seconds"].contains(item.name) ? (Double(v) as Any) : v
                }
                model.show(m)
            case "settings": // genesis://settings?section=systems
                nav.settingsSection = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "section" }?.value
                showDashboard(.settings)
            case "health": showDashboard(.health)
            case "setup": showSetup()
            case "projects": // genesis://projects?id=<project>
                nav.project = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "id" }?.value
                showDashboard(.projects)
            case "dictation": showDashboard(.dictation)
            case "career": // genesis://career?tab=Companies (a tab's name: Matches, Your jobs, Companies, About you, Profile, Search)
                if let tab = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "tab" })?.value,
                   CareerPage.Tab(rawValue: tab) != nil {
                    UserDefaults.standard.set(tab, forKey: "careerTab")
                }
                showDashboard(.career)
            case "crew", "employees": // genesis://crew?id=<crew member>&run=<run> (genesis://employees still works)
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                nav.employee = items.first { $0.name == "id" }?.value
                nav.run = items.first { $0.name == "run" }?.value
                // genesis://crew?edit=new (or a member's id)&section=permissions: open the editor there.
                nav.editing = items.first { $0.name == "edit" }?.value
                nav.editorSection = items.first { $0.name == "section" }?.value
                nav.template = items.first { $0.name == "template" }?.value // genesis://crew?edit=new&template=UI%20designer
                nav.routine = items.first { $0.name == "routine" }?.value // genesis://crew?routine=<id>
                showDashboard(.employees)
            default: break
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.stopEngine()
    }

    private func focus() {
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
    }

    /// Close the floating dots (the × on hover, or the menu): they shoot up into the menu bar icon and the panel hides.
    /// The menu bar's "Show Genesis on Screen" brings them back.
    func hideWidget() {
        guard panel.isVisible, !model.dotsLeaving else { return }
        model.widgetHover = false
        model.dotsLeaving = true
        let home = panel.frame
        // The dots gather into a point near the top of the circle; the panel then carries that point into the menu bar
        // icon (it lands on the icon) and fades at the very end.
        let pointFromTop = 140 - DotField.leavePointAbove(halfSize: 140) // in the panel, from its top edge
        var target = home
        if let icon = statusBar?.iconFrame {
            target.origin.x = icon.midX - 170
            target.origin.y = icon.midY + pointFromTop - home.height
        } else {
            target.origin.y += 300
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .milliseconds(320)) // the dots gather first
            guard let panel = self.panel else { return }
            let model = self.model
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.42
                ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                panel.animator().setFrame(target, display: true)
            }, completionHandler: {
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.12
                    panel.animator().alphaValue = 0
                }, completionHandler: {
                MainActor.assumeIsolated {
                    panel.orderOut(nil)
                    panel.setFrame(home, display: false)
                    panel.alphaValue = 1
                    model.dotsLeaving = false
                }
                })
            })
        }
    }

    /// Show the floating dots again: they rain down from above into the circle.
    func showWidget() {
        model.dotsArrival += 1
        panel.alphaValue = 1
        panel.orderFrontRegardless()
    }
}

/// Click = tap action; press and move = drag the whole panel. Right-clicks pass through to the context menu.
/// Also: hovering the circle shows a small close button at its bottom (a click hides Genesis into the menu bar), and
/// while the crew works its cluster above the circle opens the Crew page.
struct DragOrTap: NSViewRepresentable {
    let onTap: () -> Void
    var crewActive = false
    var onCrewTap: () -> Void = {}
    var onCrewHover: (Bool) -> Void = { _ in }
    var onHover: (Bool) -> Void = { _ in }
    var onClose: () -> Void = {}

    func makeNSView(context: Context) -> DragOrTapView {
        let view = DragOrTapView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: DragOrTapView, context: Context) {
        view.onTap = onTap
        view.onCrewTap = onCrewTap
        view.onCrewHover = onCrewHover
        view.onHover = onHover
        view.onClose = onClose
        view.crewActive = crewActive
    }
}

/// What a target/selector Timer calls: the run loop sends `fire` on the main thread, with no executor check, and the
/// timer (which keeps its target) holds only this, not the view it ticks for.
@MainActor final class TimerTarget: NSObject {
    private let tick: @MainActor () -> Void
    init(_ tick: @escaping @MainActor () -> Void) { self.tick = tick }
    @objc func fire() { tick() }
}

final class DragOrTapView: NSView {
    var onTap: (() -> Void)?
    var onCrewTap: (() -> Void)?
    var onCrewHover: ((Bool) -> Void)?
    var onHover: ((Bool) -> Void)?
    var onClose: (() -> Void)?
    /// A crew member is working, so the cluster above the circle is out (and clickable).
    var crewActive = false {
        didSet { if !crewActive, onCluster { onCluster = false; onCrewHover?(false) } }
    }
    private var onCluster = false
    private var overCircle = false
    private var pointerTimer: Timer?

    /// Where the close button sits: centred this far below the circle's centre, in points (WidgetView draws it there).
    static let closeBelow: CGFloat = 112
    static let closeRadius: CGFloat = 16

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        watchPointer(window != nil)
    }

    /// Where the pointer is, ten times a second: over the circle (the close button shows), on the close button, on the
    /// crew cluster. (Mouse-moved events don't reach this floating panel while another app is in front.)
    /// A target/selector timer, not a block with MainActor.assumeIsolated: that check crashed the app every hour or so
    /// (EXC_BAD_ACCESS in swift_task_isMainExecutor). The run loop calls `pointerTick` on the main thread directly.
    private func watchPointer(_ on: Bool) {
        pointerTimer?.invalidate()
        pointerTimer = nil
        guard on else { return }
        pointerTimer = Timer.scheduledTimer(timeInterval: 0.1, target: TimerTarget { [weak self] in self?.pointerTick() },
                                            selector: #selector(TimerTarget.fire),
                                            userInfo: nil, repeats: true)
    }

    private func pointerTick() {
        guard let window else { return }
        guard window.isVisible, window.alphaValue > 0.5 else {
            if overCircle { overCircle = false; onHover?(false) }
            return
        }
        let local = convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
        let circle = inCircle(local)
        if circle != overCircle { overCircle = circle; onHover?(circle) }
        let crew = onCrew(local)
        if crew != onCluster { onCluster = crew; onCrewHover?(crew) }
        if crew || onCloseButton(local) { NSCursor.pointingHand.set() }
    }

    private func inCircle(_ local: NSPoint) -> Bool {
        hypot(local.x - bounds.midX, local.y - bounds.midY) <= min(bounds.width, bounds.height) / 2
    }

    /// The close button at the bottom of the circle (only there while the pointer's over the circle).
    private func onCloseButton(_ local: NSPoint) -> Bool {
        let centre = NSPoint(x: bounds.midX, y: bounds.midY + (isFlipped ? 1 : -1) * Self.closeBelow)
        return overCircle && hypot(local.x - centre.x, local.y - centre.y) <= Self.closeRadius
    }

    /// Whether a point (this view's coordinates) is on the crew cluster: a generous target around the dots.
    private func onCrew(_ local: NSPoint) -> Bool {
        guard crewActive else { return false }
        let half = min(bounds.width, bounds.height) / 2
        let centre = NSPoint(x: bounds.midX, y: bounds.midY + (isFlipped ? -1 : 1) * DotField.crewCentreAbove(halfSize: half))
        return hypot(local.x - centre.x, local.y - centre.y) <= 18
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if let e = NSApp.currentEvent,
           e.type == .rightMouseDown || e.type == .rightMouseUp || e.modifierFlags.contains(.control) {
            return nil // let SwiftUI show the context menu
        }
        // Only inside the circle.
        let local = convert(point, from: superview)
        let r = min(bounds.width, bounds.height) / 2
        guard hypot(local.x - bounds.midX, local.y - bounds.midY) <= r else { return nil }
        return super.hitTest(point)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        let start = NSEvent.mouseLocation
        let origin = window.frame.origin
        let at = convert(event.locationInWindow, from: nil)
        let onCluster = onCrew(at)
        let onClose = onCloseButton(at)
        var dragging = false
        while let next = window.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            let now = NSEvent.mouseLocation
            if next.type == .leftMouseUp {
                if !dragging { onClose ? self.onClose?() : onCluster ? onCrewTap?() : onTap?() }
                return
            }
            if !dragging && hypot(now.x - start.x, now.y - start.y) > 4 { dragging = true }
            if dragging {
                window.setFrameOrigin(NSPoint(x: origin.x + now.x - start.x, y: origin.y + now.y - start.y))
            }
        }
    }
}
