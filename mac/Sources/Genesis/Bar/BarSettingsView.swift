import AppKit
import SwiftUI

/// Settings › Genesis bar: click, then press the keys you want.
struct BarHotkeyRecorder: View {
    let save: () -> Void
    @State private var recording = false
    @State private var monitor: Any?
    @State private var note = ""
    private var prefs: BarPrefs { BarPrefs.shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Text("Open the bar with")
                Spacer()
                Button { recording ? stop() : start() } label: {
                    Text(recording ? "Press the keys…" : prefs.label).font(.system(size: 13, weight: .medium)).monospacedDigit()
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .background(recording ? Color.accentColor.opacity(0.25) : .white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                if !prefs.isDefault && !recording {
                    Button("Reset") {
                        prefs.setHotkey(keyCode: BarPrefs.defaultKey, mods: BarPrefs.defaultMods, keyName: "Space")
                        note = ""
                        save()
                    }
                    .buttonStyle(.plain).foregroundStyle(Theme.muted)
                }
            }
            if !note.isEmpty { Text(note).font(.system(size: 12)).foregroundStyle(.orange) }
        }
        .onDisappear { stop() }
    }

    private func start() {
        note = ""
        recording = true
        prefs.pause()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            if e.keyCode == 53 { stop(); return nil } // esc: never mind
            let flags = e.modifierFlags.intersection([.command, .option, .control, .shift])
            guard !flags.intersection([.command, .option, .control]).isEmpty else {
                note = "Use at least one of ⌘, ⌥ or ⌃ with it."
                return nil
            }
            let ok = prefs.setHotkey(keyCode: Int(e.keyCode), mods: BarPrefs.carbon(flags), keyName: BarPrefs.name(e))
            note = ok ? "" : "\(BarPrefs.symbols(BarPrefs.carbon(flags)))\(BarPrefs.name(e)) is taken (⌥Space is Talk, or another app uses it). Try another."
            if ok { save() }
            stop()
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
        prefs.resume()
    }
}

/// Settings › Genesis bar: your own quicklinks ("jira 123" → your Jira), next to the built-in ones.
struct BarQuicklinksEditor: View {
    @Binding var links: [BarWeb.Quicklink]
    let save: () -> Void
    @State private var key = ""
    @State private var name = ""
    @State private var url = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Quicklinks").font(.system(size: 13, weight: .semibold))
            Text("Type the keyword, a space and what to look for. Built in: " + BarWeb.builtIn.map { "\($0.key) (\($0.name))" }.joined(separator: ", ") + ". One of yours with the same keyword replaces it.")
                .font(.system(size: 12)).foregroundStyle(Theme.muted)
            ForEach(links, id: \.self) { l in
                HStack(spacing: 10) {
                    Text(l.key).font(.system(size: 12.5, weight: .semibold, design: .monospaced)).frame(width: 60, alignment: .leading)
                    Text(l.name).frame(width: 120, alignment: .leading).lineLimit(1)
                    Text(l.url).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button { links.removeAll { $0 == l }; save() } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain).foregroundStyle(Theme.muted)
                }
            }
            HStack(spacing: 8) {
                field("Keyword", $key).frame(width: 80)
                field("Name", $name).frame(width: 130)
                field("https://…?q=%s", $url)
                Button("Add") { add() }.buttonStyle(.plain).font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background(.white.opacity(0.1), in: Capsule())
            }
            if !url.isEmpty && !url.contains("%s") {
                Text("Put %s where what you type should go.").font(.system(size: 12)).foregroundStyle(.orange)
            }
        }
    }

    private func field(_ prompt: String, _ text: Binding<String>) -> some View {
        TextField(prompt, text: text).textFieldStyle(.plain).padding(8)
            .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .onSubmit { add() }
    }

    private func add() {
        let k = key.trimmingCharacters(in: .whitespaces).lowercased(), u = url.trimmingCharacters(in: .whitespaces)
        guard !k.isEmpty, !k.contains(" "), u.contains("%s"), URL(string: u.replacingOccurrences(of: "%s", with: "x")) != nil else { return }
        links.removeAll { $0.key == k }
        links.append(BarWeb.Quicklink(key: k, name: name.trimmingCharacters(in: .whitespaces).isEmpty ? k : name.trimmingCharacters(in: .whitespaces), url: u))
        key = ""; name = ""; url = ""
        save()
    }
}
