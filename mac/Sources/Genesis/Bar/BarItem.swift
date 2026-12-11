import AppKit
import SwiftUI

/// A tile colour for a result's icon (the mockups' gradients).
enum BarTint: Hashable {
    case accent, red, orange, blue, green, gray, purple, teal, plain

    var colors: [Color] {
        switch self {
        case .accent: [Color(red: 0.42, green: 0.77, blue: 1), Color(red: 0.24, green: 0.49, blue: 0.96)]
        case .red: [Color(red: 1, green: 0.48, blue: 0.43), Color(red: 0.9, green: 0.27, blue: 0.23)]
        case .orange: [Color(red: 1, green: 0.75, blue: 0.4), Color(red: 0.94, green: 0.54, blue: 0.14)]
        case .blue: [Color(red: 0.48, green: 0.65, blue: 1), Color(red: 0.29, green: 0.39, blue: 0.91)]
        case .green: [Color(red: 0.44, green: 0.88, blue: 0.63), Color(red: 0.14, green: 0.66, blue: 0.39)]
        case .gray: [Color(white: 0.56), Color(white: 0.37)]
        case .purple: [Color(red: 0.77, green: 0.55, blue: 1), Color(red: 0.51, green: 0.31, blue: 0.9)]
        case .teal: [Color(red: 0.38, green: 0.88, blue: 0.84), Color(red: 0.12, green: 0.62, blue: 0.6)]
        case .plain: [.clear, .clear]
        }
    }
}

enum BarIcon: Hashable {
    /// An SF Symbol on a coloured tile.
    case symbol(String, BarTint)
    /// The Finder icon of an app or file.
    case path(String)
    /// A plain colour dot (a calendar's colour).
    case dot(NSColor)
}

/// A key and modifiers, shown as key caps and matched against key presses.
struct BarShortcut: Hashable {
    var key: String // "y", "↵", "⌫", "1"
    var command = true
    var shift = false
    var option = false

    var caps: [String] { (option ? ["⌥"] : []) + (shift ? ["⇧"] : []) + (command ? ["⌘"] : []) + [key.uppercased()] }

    func matches(_ e: NSEvent) -> Bool {
        let m = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard m.contains(.command) == command, m.contains(.shift) == shift, m.contains(.option) == option else { return false }
        switch key {
        case "↵": return e.keyCode == 36 || e.keyCode == 76
        case "⌫": return e.keyCode == 51
        default: return e.charactersIgnoringModifiers?.lowercased() == key.lowercased()
        }
    }
}

/// Something you can do with a result. The first of an item's actions is what ↵ does.
struct BarAction: Identifiable {
    let id = UUID()
    var title: String
    var symbol: String
    var shortcut: BarShortcut? = nil
    var section: String? = nil
    var destructive = false
    /// Stays open after (e.g. turning the volume down a step); otherwise the bar closes.
    var keepsOpen = false
    var run: @MainActor () -> Void
}

/// One result in the bar.
struct BarItem: Identifiable {
    /// Stable, for learning what you pick (e.g. "app:/Applications/Figma.app").
    var id: String
    var section: String
    var title: String
    var subtitle = ""
    var kind = ""
    var icon: BarIcon
    /// A green dot: something is happening (a crew member working).
    var live = false
    var actions: [BarAction]
    /// How well it matches what was typed (higher first, within its section).
    var score: Double = 0
    /// The footer's word for ↵ ("Open", "Run", "Copy").
    var primary: String { actions.first?.title ?? "Open" }
}

/// How well `query` matches `text`: 0 when it doesn't. Prefix beats word start beats initials beats anywhere beats letters in order.
func barMatch(_ query: String, _ text: String) -> Double {
    let q = query.lowercased().trimmingCharacters(in: .whitespaces)
    let t = text.lowercased()
    guard !q.isEmpty else { return 1 }
    if t == q { return 100 }
    if t.hasPrefix(q) { return 90 - Double(t.count - q.count) * 0.1 }
    let words = t.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    if words.contains(where: { $0.hasPrefix(q) }) { return 75 }
    let initials = String(words.compactMap(\.first))
    if initials.hasPrefix(q.replacingOccurrences(of: " ", with: "")) && q.count >= 2 { return 70 }
    if t.contains(q) { return 55 }
    // Every letter in order ("vsc" in "Visual Studio Code"), closer together scores higher.
    var i = t.startIndex, first: String.Index?, last = t.startIndex
    for c in q where c != " " {
        guard let f = t[i...].firstIndex(of: c) else { return 0 }
        if first == nil { first = f }
        last = f
        i = t.index(after: f)
    }
    guard let first else { return 0 }
    let spread = Double(t.distance(from: first, to: last) + 1)
    return 20 + 20 * Double(q.count) / spread
}
