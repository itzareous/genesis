import AppKit
import Carbon.HIToolbox
import Observation

/// The bar's settings from genesis.config.json → bar (GenesisSettings loads and saves them): its hotkey and your own
/// quicklinks. Changing the hotkey takes effect at once.
@MainActor @Observable
final class BarPrefs {
    static let shared = BarPrefs()
    static let defaultKey = kVK_Space, defaultMods = optionKey | shiftKey

    private(set) var keyCode = BarPrefs.defaultKey
    private(set) var mods = BarPrefs.defaultMods
    private(set) var keyName = "Space"
    var label: String { Self.symbols(mods) + keyName }
    var isDefault: Bool { keyCode == Self.defaultKey && mods == Self.defaultMods }

    /// Yours ("jira" → https://…/browse/%s); one with a built-in's keyword replaces it.
    var customLinks: [BarWeb.Quicklink] = []
    var quicklinks: [BarWeb.Quicklink] {
        let keys = Set(customLinks.map(\.key))
        return customLinks + BarWeb.builtIn.filter { !keys.contains($0.key) }
    }

    @ObservationIgnored private var hotkey: Hotkey?
    @ObservationIgnored var onPress: () -> Void = {}

    /// Register the hotkey; if it can't be had (⌥Space is Talk, or another app holds it), the old one stays.
    @discardableResult
    func setHotkey(keyCode: Int, mods: Int, keyName: String) -> Bool {
        hotkey = nil // unregistered
        if let h = Hotkey(keyCode: keyCode, modifiers: mods, id: 2, handler: { [weak self] in self?.onPress() }) {
            hotkey = h
            self.keyCode = keyCode
            self.mods = mods
            self.keyName = keyName
            return true
        }
        hotkey = Hotkey(keyCode: self.keyCode, modifiers: self.mods, id: 2, handler: { [weak self] in self?.onPress() })
        return false
    }

    /// While recording a new one, the old one mustn't fire.
    func pause() { hotkey = nil }
    func resume() { if hotkey == nil { setHotkey(keyCode: keyCode, mods: mods, keyName: keyName) } }

    static func symbols(_ mods: Int) -> String {
        (mods & controlKey != 0 ? "⌃" : "") + (mods & optionKey != 0 ? "⌥" : "") + (mods & shiftKey != 0 ? "⇧" : "") + (mods & cmdKey != 0 ? "⌘" : "")
    }

    static func carbon(_ flags: NSEvent.ModifierFlags) -> Int {
        (flags.contains(.command) ? cmdKey : 0) | (flags.contains(.option) ? optionKey : 0) | (flags.contains(.control) ? controlKey : 0) | (flags.contains(.shift) ? shiftKey : 0)
    }

    /// A key's name as shown on the key caps.
    static func name(_ e: NSEvent) -> String {
        let named: [UInt16: String] = [49: "Space", 36: "↩", 48: "⇥", 51: "⌫", 117: "⌦", 123: "←", 124: "→", 125: "↓", 126: "↑", 115: "↖", 119: "↘", 116: "⇞", 121: "⇟",
                                       122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12"]
        if let n = named[e.keyCode] { return n }
        return (e.charactersIgnoringModifiers ?? "?").uppercased()
    }
}

/// What you pick from the bar, so things you use often come first in their section (data/bar-picks.json).
@MainActor
final class BarPicks {
    static let shared = BarPicks()
    private struct Pick: Codable { var count: Int; var last: Date }
    private var picks: [String: Pick] = [:]
    private var file: URL?

    func configure(dataDir: URL) {
        file = dataDir.appendingPathComponent("bar-picks.json")
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        if let file, let data = try? Data(contentsOf: file) { picks = (try? d.decode([String: Pick].self, from: data)) ?? [:] }
    }

    /// Not the one-off kinds (a sum, a question, a search, a new event).
    private static func counts(_ id: String) -> Bool {
        !(id == "calc" || id.hasPrefix("genesis:ask") || id.hasPrefix("web:") || id.hasPrefix("cal:new") || id.hasPrefix("crew:task") || id.hasPrefix("clip:"))
    }

    func picked(_ id: String) {
        guard Self.counts(id) else { return }
        var p = picks[id] ?? Pick(count: 0, last: Date())
        p.count += 1
        p.last = Date()
        picks[id] = p
        // Only the most used few hundred.
        if picks.count > 400 { picks = Dictionary(uniqueKeysWithValues: picks.sorted { boost(of: $0.value) > boost(of: $1.value) }.prefix(300).map { ($0.key, $0.value) }) }
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        if let file, let data = try? e.encode(picks) { try? data.write(to: file, options: .atomic) }
    }

    /// Up to about +25: how often, fading over a couple of weeks since the last time.
    func boost(_ id: String) -> Double { picks[id].map(boost(of:)) ?? 0 }

    private func boost(of p: Pick) -> Double {
        let days = Date().timeIntervalSince(p.last) / 86400
        return min(log2(Double(p.count) + 1) * 6, 25) * exp(-days / 14)
    }
}
