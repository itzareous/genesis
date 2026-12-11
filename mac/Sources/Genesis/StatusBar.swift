import AppKit

/// Genesis's mark: a small sphere of dots, drawn in code so it stays crisp at any size.
enum GenesisGlyph {
    static func image(size: CGFloat, template: Bool = true) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let c = CGPoint(x: rect.midX, y: rect.midY)
            let r = size * 0.42
            let color: NSColor = template ? .black : .white
            // Rings of dots, smaller and fainter towards the edge, like a sphere seen head-on.
            let rings: [(radius: CGFloat, count: Int, dot: CGFloat, alpha: CGFloat)] = [
                (0, 1, 0.14, 1), (0.36, 6, 0.12, 1), (0.68, 11, 0.1, 0.9), (0.95, 16, 0.075, 0.75),
            ]
            for ring in rings {
                for i in 0..<ring.count {
                    let a = CGFloat(i) / CGFloat(ring.count) * 2 * .pi + ring.radius * 1.7
                    let p = CGPoint(x: c.x + cos(a) * ring.radius * r, y: c.y + sin(a) * ring.radius * r)
                    let d = ring.dot * size
                    color.withAlphaComponent(ring.alpha).setFill()
                    NSBezierPath(ovalIn: CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d)).fill()
                }
            }
            return true
        }
        image.isTemplate = template
        return image
    }
}

/// The menu bar item: open the dashboard, talk, type, and show or hide the floating Genesis.
@MainActor
final class StatusBar: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let model: Genesis
    private let actions: Actions

    struct Actions {
        let dashboard: () -> Void
        let settings: () -> Void
        let talk: () -> Void
        let type: () -> Void
        let toggleWidget: () -> Void
        let widgetVisible: () -> Bool
    }

    /// Where the menu bar icon is on screen (the floating dots fly up into it when you close them).
    var iconFrame: NSRect? { item.button?.window?.frame }

    init(model: Genesis, actions: Actions) {
        self.model = model
        self.actions = actions
        super.init()
        item.button?.image = GenesisGlyph.image(size: 18)
        item.button?.toolTip = "Genesis"
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        // Muted: the icon dims, so it's plain at a glance that Genesis won't speak.
        model.onMutedChange = { [weak self] muted in self?.showMuted(muted) }
        showMuted(model.muted)
    }

    private func showMuted(_ muted: Bool) {
        item.button?.appearsDisabled = muted
        item.button?.toolTip = muted ? "Genesis (muted \(model.mutedLabel))" : "Genesis"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let status = NSMenuItem(title: statusLine, action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())
        add(menu, "Open Dashboard", #selector(openDashboard), key: "d")
        add(menu, "Settings…", #selector(openSettings), key: ",")
        add(menu, model.state == .listening ? "Stop Listening" : "Talk  (⌥Space)", #selector(talk))
        add(menu, "Type a Message…  (⌥⇧Space)", #selector(type))
        menu.addItem(.separator())
        if model.muted {
            add(menu, "Unmute Genesis", #selector(unmute))
        } else {
            let mute = NSMenuItem(title: "Mute Genesis", action: nil, keyEquivalent: "")
            let times = NSMenu()
            add(times, "For 1 Hour", #selector(muteHour))
            add(times, "For the Rest of the Day", #selector(muteDay))
            add(times, "Until I Unmute", #selector(muteUntilUnmuted))
            mute.submenu = times
            menu.addItem(mute)
        }
        let hands = add(menu, "Listen for “Genesis”", #selector(toggleHandsFree))
        hands.state = model.handsFree ? .on : .off
        let show = add(menu, "Show Genesis on Screen", #selector(toggleWidget))
        show.state = actions.widgetVisible() ? .on : .off
        menu.addItem(.separator())
        add(menu, model.teach.recording ? "Stop Watching" : "Teach by Watching…", #selector(teachToggle))
        add(menu, "Stop the Crew", #selector(stopCrew))
        menu.addItem(.separator())
        add(menu, "Quit Genesis", #selector(quit), key: "q")
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        menu.addItem(item)
        return item
    }

    private var statusLine: String {
        switch model.state {
        case .offline: "Genesis is starting up…"
        case .booting: "Genesis is booting…"
        case .idle where model.muted: "Genesis is muted \(model.mutedLabel)"
        case .idle: model.handsFree ? "Genesis is online · listening for its name" : "Genesis is online"
        case .listening: "Listening…"
        case .transcribing: "Hearing you…"
        case .thinking: "Thinking…"
        case .speaking: "Speaking…"
        }
    }

    @objc private func openDashboard() { actions.dashboard() }
    @objc private func openSettings() { actions.settings() }
    @objc private func talk() { actions.talk() }
    @objc private func type() { actions.type() }
    @objc private func toggleHandsFree() { model.handsFree.toggle() }
    @objc private func stopCrew() { model.stopCrew() }
    @objc private func muteHour() { model.mute(minutes: 60) }
    @objc private func muteDay() { model.mute(restOfDay: true) }
    @objc private func muteUntilUnmuted() { model.mute() }
    @objc private func unmute() { model.unmute() }
    @objc private func teachToggle() { model.teach.recording ? model.teach.stop() : model.startTeaching() }
    @objc private func toggleWidget() { actions.toggleWidget() }
    @objc private func quit() { NSApp.terminate(nil) }
}
