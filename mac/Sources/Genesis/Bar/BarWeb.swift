import AppKit

/// Web addresses, quicklinks ("gh genesis", "yt lofi") and a web search fallback.
@MainActor
final class BarWeb: BarProvider {
    struct Quicklink: Hashable {
        let key: String; let name: String; let url: String; var symbol = "link"; var tint = BarTint.gray
    }

    /// "%s" is what you type after the keyword.
    static let builtIn = [
        Quicklink(key: "g", name: "Google", url: "https://www.google.com/search?q=%s", symbol: "magnifyingglass", tint: .blue),
        Quicklink(key: "gh", name: "GitHub", url: "https://github.com/search?q=%s", symbol: "chevron.left.forwardslash.chevron.right", tint: .gray),
        Quicklink(key: "yt", name: "YouTube", url: "https://www.youtube.com/results?search_query=%s", symbol: "play.rectangle.fill", tint: .red),
        Quicklink(key: "w", name: "Wikipedia", url: "https://en.wikipedia.org/wiki/Special:Search?search=%s", symbol: "book.closed", tint: .gray),
        Quicklink(key: "maps", name: "Apple Maps", url: "maps://?q=%s", symbol: "map.fill", tint: .green),
        Quicklink(key: "def", name: "Dictionary", url: "dict://%s", symbol: "character.book.closed", tint: .purple),
    ]

    func items(for q: String) -> [BarItem] {
        var out: [BarItem] = []
        if let url = Self.address(q) {
            out.append(open(url, title: "Open \(url.host ?? q)", subtitle: url.absoluteString, symbol: "safari", tint: .blue, score: 95))
        }
        let parts = q.split(separator: " ", maxSplits: 1).map(String.init)
        let quicklinks = BarPrefs.shared.quicklinks
        if parts.count == 2, let link = quicklinks.first(where: { $0.key == parts[0].lowercased() }), let url = Self.fill(link.url, parts[1]) {
            out.append(open(url, title: "Search \(link.name)", subtitle: "“\(parts[1])”", symbol: link.symbol, tint: link.tint, score: 98))
        } else if parts.count == 1 {
            // Typing a keyword on its own: show what it does.
            for link in quicklinks where link.key == q.lowercased() || barMatch(q, link.name) >= 75 {
                out.append(BarItem(id: "web:ql:\(link.key)", section: "Web", title: "Search \(link.name)", subtitle: "Type “\(link.key) ” and what to search", kind: "Quicklink",
                                   icon: .symbol(link.symbol, link.tint),
                                   actions: [BarAction(title: "Use", symbol: "text.cursor", keepsOpen: true) { BarController.shared?.model.query = "\(link.key) " }], score: 60))
            }
        }
        if out.isEmpty, q.count >= 3, let url = Self.fill(Self.builtIn[0].url, q) {
            var g = open(url, title: "Search Google", subtitle: "“\(q)”", symbol: "magnifyingglass", tint: .blue, score: 1)
            g.id = "web:fallback" // a last line, under Ask Genesis
            out.append(g)
        }
        return out
    }

    private func open(_ url: URL, title: String, subtitle: String, symbol: String, tint: BarTint, score: Double) -> BarItem {
        BarItem(id: "web:\(title)", section: "Web", title: title, subtitle: subtitle, kind: "Web", icon: .symbol(symbol, tint),
                actions: [
                    BarAction(title: "Open in Browser", symbol: "safari") { NSWorkspace.shared.open(url) },
                    BarAction(title: "Copy Link", symbol: "link", shortcut: BarShortcut(key: "c", shift: true)) { barCopy(url.absoluteString) },
                ], score: score)
    }

    static func fill(_ template: String, _ text: String) -> URL? {
        let q = text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&+=?#"))) ?? text
        return URL(string: template.replacingOccurrences(of: "%s", with: q))
    }

    /// Something that looks like an address: "github.com/x", "https://…", "localhost:3000".
    static func address(_ q: String) -> URL? {
        let s = q.trimmingCharacters(in: .whitespaces)
        guard !s.contains(" "), s.count >= 4 else { return nil }
        if s.hasPrefix("http://") || s.hasPrefix("https://") { return URL(string: s) }
        if s.wholeMatch(of: #/(localhost|\d{1,3}(\.\d{1,3}){3})(:\d+)?(\/.*)?/#) != nil { return URL(string: "http://\(s)") }
        guard s.wholeMatch(of: #/([a-z0-9-]+\.)+[a-z]{2,}(:\d+)?(\/\S*)?/#.ignoresCase()) != nil else { return nil }
        // Not a file name ("notes.md", "resume.pdf").
        let tld = s.split(separator: "/")[0].split(separator: ".").last.map(String.init)?.lowercased() ?? ""
        let fileish: Set<String> = ["md", "txt", "pdf", "png", "jpg", "jpeg", "gif", "swift", "ts", "js", "json", "py", "zip", "doc", "docx", "csv", "html", "css", "mov", "mp4", "mp3", "app", "dmg", "sh"]
        return fileish.contains(tld) ? nil : URL(string: "https://\(s)")
    }
}
