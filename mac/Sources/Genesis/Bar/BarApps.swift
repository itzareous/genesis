import AppKit

/// Apps: indexed from the usual folders (no permission needed), looked up as you type.
@MainActor
final class BarApps: BarProvider {
    struct App: Sendable { let name: String; let path: String }
    private var apps: [App] = []
    private var scanned = Date.distantPast
    private var scanning = false

    init() { rescan() }

    private func rescan() {
        guard !scanning else { return }
        scanning = true
        Task.detached(priority: .utility) {
            let found = Self.scan()
            await MainActor.run {
                self.apps = found
                self.scanned = Date()
                self.scanning = false
            }
        }
    }

    nonisolated private static func scan() -> [App] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let roots = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities", "\(home)/Applications", "/System/Library/CoreServices/Applications"]
        var out: [App] = [], seen = Set<String>()
        func add(_ path: String) {
            let name = fm.displayName(atPath: path).replacingOccurrences(of: ".app", with: "")
            guard seen.insert(name.lowercased()).inserted else { return }
            out.append(App(name: name, path: path))
        }
        for root in roots {
            for entry in (try? fm.contentsOfDirectory(atPath: root)) ?? [] where !entry.hasPrefix(".") {
                let path = "\(root)/\(entry)"
                if entry.hasSuffix(".app") { add(path); continue }
                // One folder down ("Adobe Photoshop 2026/Adobe Photoshop 2026.app").
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue {
                    for sub in (try? fm.contentsOfDirectory(atPath: path)) ?? [] where sub.hasSuffix(".app") { add("\(path)/\(sub)") }
                }
            }
        }
        add("/System/Library/CoreServices/Finder.app")
        return out
    }

    func items(for q: String) -> [BarItem] {
        if Date().timeIntervalSince(scanned) > 120 { rescan() } // new apps show up within a couple of minutes
        let running = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.path })
        return apps.compactMap { app -> BarItem? in
            let s = barMatch(q, app.name)
            guard s >= 35 else { return nil }
            return item(app, running: running.contains(app.path), score: s)
        }
        .sorted { $0.score > $1.score }
        .prefix(8).map { $0 }
    }

    private func item(_ app: App, running: Bool, score: Double) -> BarItem {
        let url = URL(fileURLWithPath: app.path)
        var actions = [
            BarAction(title: "Open", symbol: "arrow.up.forward.app") {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            },
            BarAction(title: "Show in Finder", symbol: "folder", shortcut: BarShortcut(key: "f", shift: true)) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            },
            BarAction(title: "Copy Path", symbol: "doc.on.doc", shortcut: BarShortcut(key: "c", shift: true)) { barCopy(app.path) },
        ]
        if running {
            actions.append(BarAction(title: "Quit", symbol: "xmark.circle", shortcut: BarShortcut(key: "q", option: true)) {
                NSWorkspace.shared.runningApplications.first { $0.bundleURL?.path == app.path }?.terminate()
            })
        }
        return BarItem(id: "app:\(app.path)", section: "Applications", title: app.name, kind: running ? "Running" : "Application",
                       icon: .path(app.path), actions: actions, score: score)
    }
}

/// Files and folders: Spotlight's index, newest-used first. Spotlight answers a moment later, so the list updates.
@MainActor
final class BarFiles: NSObject, BarProvider {
    private let query = NSMetadataQuery()
    private var searchedFor = ""
    private var found: [String] = []
    private var pending: Task<Void, Never>?
    private let changed: () -> Void
    private weak var bar: BarModel?

    init(bar: BarModel, changed: @escaping () -> Void) {
        self.bar = bar
        self.changed = changed
        super.init()
        query.searchScopes = [NSMetadataQueryUserHomeScope]
        query.sortDescriptors = [NSSortDescriptor(key: "kMDItemLastUsedDate", ascending: false)]
        NotificationCenter.default.addObserver(self, selector: #selector(gathered), name: .NSMetadataQueryDidFinishGathering, object: query)
    }

    func items(for q: String) -> [BarItem] {
        guard q.count >= 2 else { return [] }
        if q != searchedFor {
            searchedFor = q
            pending?.cancel()
            pending = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(110)) // wait for a pause in typing
                guard let self, !Task.isCancelled else { return }
                self.search(q)
            }
        }
        // Until Spotlight answers, what it found for the last query, if it still fits.
        return found.compactMap { path -> BarItem? in
            let name = (path as NSString).lastPathComponent
            let s = barMatch(q, name)
            return s > 0 ? item(path, score: s) : nil
        }
    }

    private func search(_ q: String) {
        query.stop()
        query.predicate = NSPredicate(format: "%K CONTAINS[cd] %@ AND %K != %@ AND %K != %@",
                                      NSMetadataItemDisplayNameKey, q, NSMetadataItemContentTypeKey, "com.apple.application-bundle",
                                      NSMetadataItemContentTypeKey, "com.apple.systempreference.prefpane")
        query.start()
    }

    @objc private func gathered() {
        query.disableUpdates()
        defer { query.enableUpdates(); query.stop() }
        var paths: [String] = []
        for i in 0..<min(query.resultCount, 60) {
            guard let item = query.result(at: i) as? NSMetadataItem, let path = item.value(forAttribute: NSMetadataItemPathKey) as? String else { continue }
            // Not the insides of apps, libraries, caches or dependencies.
            if path.contains("/Library/") || path.contains("/node_modules/") || path.contains("/.") || path.contains(".app/") { continue }
            paths.append(path)
            if paths.count >= 12 { break }
        }
        found = paths
        changed()
    }

    private func item(_ path: String, score: Double) -> BarItem {
        let url = URL(fileURLWithPath: path)
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let parent = (url.deletingLastPathComponent().path.replacingOccurrences(of: home, with: "~") as NSString).pathComponents
        let place = parent.suffix(2).joined(separator: " › ")
        let actions = [
            BarAction(title: "Open", symbol: "arrow.up.forward.square") { NSWorkspace.shared.open(url) },
            BarAction(title: "Quick Look", symbol: "eye", shortcut: BarShortcut(key: "y")) {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/qlmanage")
                p.arguments = ["-p", path]
                p.standardOutput = FileHandle.nullDevice
                p.standardError = FileHandle.nullDevice
                try? p.run()
            },
            BarAction(title: "Show in Finder", symbol: "folder", shortcut: BarShortcut(key: "f", shift: true)) { NSWorkspace.shared.activateFileViewerSelecting([url]) },
            BarAction(title: "Copy Path", symbol: "doc.on.doc", shortcut: BarShortcut(key: "c", shift: true)) { barCopy(path) },
            BarAction(title: "Ask Genesis About This \(isDir.boolValue ? "Folder" : "File")", symbol: "sparkles", shortcut: BarShortcut(key: "a", shift: true),
                      section: "Genesis", keepsOpen: true) { [weak self] in
                self?.bar?.ask("Have a look at \(isDir.boolValue ? "this folder" : "this file") and tell me briefly what it is: \(path)")
            },
            BarAction(title: "Move to Trash", symbol: "trash", shortcut: BarShortcut(key: "⌫"), destructive: true) {
                NSWorkspace.shared.recycle([url])
            },
        ]
        return BarItem(id: "file:\(path)", section: "Files", title: url.lastPathComponent, subtitle: place, kind: isDir.boolValue ? "Folder" : "File",
                       icon: .path(path), actions: actions, score: score)
    }
}

/// Put text on the clipboard.
@MainActor
func barCopy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}
