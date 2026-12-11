import AVFoundation
import SwiftUI

/// Dashboard → Dictation: what you've dictated (History), and how dictation works for you (Settings).
struct DictationPage: View {
    let model: Genesis
    @Bindable var settings: GenesisSettings
    @AppStorage("dictationTab") private var tab = Tab.history
    @State private var newWords = ""
    @State private var note = ""
    @State private var micReady = true
    @State private var typingReady = true

    enum Tab: String, CaseIterable { case history = "History", settings = "Settings" }

    private var key: DictationKey.Key { DictationKey.Key(rawValue: settings.dictationKey) ?? .control }
    private var mode: DictationKey.Mode { DictationKey.Mode(rawValue: settings.dictationMode) ?? .hold }
    /// How you dictate, in words, for the header and the first-run steps.
    private var how: String {
        mode == .tap ? "Tap \(key.short), talk, tap it again" : "Hold \(key.short), talk, let go"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                PageHeader(title: "Dictation", subtitle: "\(how): your words are typed wherever your cursor is, in any app.")
                if settings.dictationOn && (!micReady || !typingReady) { setUp }
                tabs
                switch tab {
                case .history: DictationHistoryView(model: model, history: model.dictations, settings: settings, keyName: key.short, tap: mode == .tap) { tab = .settings }
                case .settings: settingsCards
                }
            }
            .padding(.horizontal, 34)
            .padding(.top, 30)
            .padding(.bottom, 30)
        }
        .scrollIndicators(.never)
        .onAppear { settings.load(); model.dictations.load() }
        .task {
            // Permissions can change in System Settings while this page is open.
            while !Task.isCancelled {
                micReady = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
                typingReady = Hands.allowed(prompt: false)
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private var tabs: some View {
        HStack(spacing: 6) {
            ForEach(Tab.allCases, id: \.self) { t in
                Button { tab = t } label: {
                    Text(t.rawValue).font(.system(size: 14, weight: .medium))
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .background(tab == t ? Theme.text : Color.clear, in: Capsule())
                        .foregroundStyle(tab == t ? Theme.bg : Theme.muted)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(Theme.card, in: Capsule())
    }

    /// Shown only when something dictation needs is missing, with the way to fix it.
    private var setUp: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Finish setting up dictation").font(.system(size: 18, weight: .semibold))
            Text("macOS asks once for each of these. Turn Genesis on in the list that opens, then come back here.")
                .font(.system(size: 13)).foregroundStyle(Theme.muted)
            if !micReady {
                need("Microphone", "So Genesis can hear you.", url: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
            }
            if !typingReady {
                need("Accessibility", "So Genesis can type into other apps. Until then, your words are kept in History to copy.",
                     url: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func need(_ title: String, _ why: String, url: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(why).font(.system(size: 13)).foregroundStyle(Theme.muted)
            }
            Spacer()
            RoundButton(title: "Open Settings", icon: "arrow.up.forward") {
                if let u = URL(string: url) { NSWorkspace.shared.open(u) }
            }
        }
    }

    @ViewBuilder private var settingsCards: some View {
        card("Dictation", note: settings.dictationOn
             ? (mode == .tap
                ? "Tap \(key.short) on its own and talk. Genesis glides to the bottom of the screen while it listens; tap \(key.short) again and the words go in (Esc throws them away)."
                : "Hold \(key.short) on its own and talk. Genesis glides to the bottom of the screen while it listens; let go and the words go in.")
             : "Off. The key does nothing.") {
            Toggle("Use dictation", isOn: Binding(
                get: { settings.dictationOn },
                set: { settings.dictationOn = $0; save() }))
            .toggleStyle(.switch)
        }

        card("Clean-up", note: settings.dictationCleanup
             ? "Claude tidies what you said before it goes in: punctuation, ums and repeats out, misheard words fixed, names from your dictionary spelled right. Usually a second or two. If it can't (offline, or at your usage limit) your words go in as heard and Genesis tells you."
             : "Off. Your words go in exactly as the Mac heard them.") {
            Toggle("Clean up with Claude", isOn: Binding(
                get: { settings.dictationCleanup },
                set: { settings.dictationCleanup = $0; save() }))
            .toggleStyle(.switch)
            .disabled(!settings.dictationOn)
            if settings.dictationCleanup {
                option("Lists and paragraphs", "Go through a few points and they become bullet points; a long dictation gets paragraphs.",
                       isOn: Binding(get: { settings.dictationStructure }, set: { settings.dictationStructure = $0; save() }))
                option("Fix grammar slips", "Small slips an accent or the recogniser causes are mended (“I'm going to home” → “I'm going home”). Your words and tone stay.",
                       isOn: Binding(get: { settings.dictationGrammar }, set: { settings.dictationGrammar = $0; save() }))
            }
        }

        card("Learn from your corrections", note: settings.dictationLearn
             ? "When you fix a dictation in History (Edit), the clean-up learns from it: the same mishearings, spellings and layout come out right next time. Kept on this Mac."
             : "Off. Your edits in History change only that entry.") {
            Toggle("Learn from my corrections", isOn: Binding(
                get: { settings.dictationLearn },
                set: { settings.dictationLearn = $0; save() }))
            .toggleStyle(.switch)
            .disabled(!settings.dictationOn || !settings.dictationCleanup)
            HStack {
                let n = model.dictations.corrections
                Text(n == 0 ? "Nothing learned yet." : "Learned from \(n) correction\(n == 1 ? "" : "s").")
                    .font(.system(size: 13)).foregroundStyle(Theme.muted)
                Spacer()
                if n > 0 {
                    Button("Forget them") { model.dictations.forgetCorrections() }
                        .buttonStyle(.plain).font(.system(size: 13)).foregroundStyle(Theme.muted)
                }
            }
        }

        card("How you dictate", note: mode == .tap
             ? "Tap the key to start, then talk with your hands free (type or click as you like); tap it again to put the words in, or press Esc to throw them away."
             : "Hold the key the whole time you talk; let go to put the words in.") {
            Picker("", selection: Binding(
                get: { settings.dictationMode },
                set: { settings.dictationMode = $0; save() })) {
                ForEach(DictationKey.Mode.allCases) { m in Text(m.label).tag(m.rawValue) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .disabled(!settings.dictationOn)
        }

        card("Key", note: "Pressed with another key it stays a normal shortcut (\(key.short)+C still does what it always did).") {
            Picker("", selection: Binding(
                get: { settings.dictationKey },
                set: { settings.dictationKey = $0; save() })) {
                ForEach(DictationKey.Key.allCases) { k in Text(k.label).tag(k.rawValue) }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            .disabled(!settings.dictationOn)
            if key == .fn {
                Text("Typeless also uses Fn, and macOS may open the emoji picker or its own dictation on Fn (System Settings › Keyboard › “Press 🌐 key to”). Set that to “Do Nothing” or pick another key.")
                    .font(.system(size: 12)).foregroundStyle(.orange)
            }
        }

        card("History", note: settings.dictationHistory
             ? "What you dictate is kept on this Mac for \(DictationHistory.keepDays) days, so you can find it, copy it or see what was heard. It never leaves your Mac."
             : "Off. Nothing you dictate is kept.") {
            Toggle("Keep a history", isOn: Binding(
                get: { settings.dictationHistory },
                set: { settings.dictationHistory = $0; save() }))
            .toggleStyle(.switch)
        }

        card("Dictionary", note: "Names and words Genesis should recognise and spell right when you dictate: people, products, places, jargon. Used by the Mac's recogniser and by the clean-up.") {
            HStack(spacing: 10) {
                TextField("Add words, separated by commas", text: $newWords)
                    .textFieldStyle(.plain).padding(10)
                    .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .onSubmit(add)
                RoundButton(title: "Add", icon: "plus", action: add)
            }
            if !note.isEmpty { Text(note).font(.system(size: 12)).foregroundStyle(Theme.muted) }
            WordChips(words: settings.dictionary, removable: true) { settings.removeWord($0); applyWords() }
            if settings.dictionary.isEmpty {
                Text("Nothing added yet.").font(.system(size: 13)).foregroundStyle(Theme.faint)
            }
            Text("Always known").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted).padding(.top, 4)
            WordChips(words: settings.builtInWords, removable: false) { _ in }
        }
    }

    private func option(_ title: String, _ detail: String, isOn: Binding<Bool>) -> some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14, weight: .medium))
                Text(detail).font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            Spacer()
            Toggle("", isOn: isOn).toggleStyle(.switch).labelsHidden().disabled(!settings.dictationOn)
        }
        .padding(.top, 2)
    }

    private func save() {
        settings.saveDictation()
        model.applyDictationSettings()
    }

    private func add() {
        let text = newWords
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        if settings.addWords(text) {
            newWords = ""
            note = ""
            applyWords()
        } else {
            note = "Already in the dictionary."
        }
    }

    /// New words reach the recogniser when the ear restarts (a second; Genesis itself keeps running).
    private func applyWords() {
        model.restartEar()
    }

    private func card<Content: View>(_ title: String, note: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.system(size: 18, weight: .semibold))
            Text(note).font(.system(size: 13)).foregroundStyle(Theme.muted)
            content()
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

/// Everything you've dictated, newest first, by day: copy it again, see what was heard, or remove it.
private struct DictationHistoryView: View {
    let model: Genesis
    let history: DictationHistory
    let settings: GenesisSettings
    let keyName: String
    /// Tap to start, tap to finish (rather than hold).
    let tap: Bool
    let openSettings: () -> Void
    @State private var search = ""
    @State private var confirmClear = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if history.entries.isEmpty {
                empty
            } else {
                stats
                SearchField(text: $search, prompt: "Search what you've dictated")
                if filtered.isEmpty {
                    Empty(icon: "magnifyingglass", text: "No matches.")
                } else {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(groups, id: \.day) { group in
                            Text(dayTitle(group.day))
                                .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted)
                                .padding(.top, 12).padding(.leading, 4)
                            ForEach(group.entries) { e in
                                DictationRow(entry: e, remove: { history.delete($0) },
                                             correct: { history.correct($0, to: $1, learn: settings.dictationLearn && settings.dictationCleanup) },
                                             cleanUp: { entry in
                                                 let r = await model.tidy(entry.heard, app: entry.app)
                                                 guard let text = r.text, !text.isEmpty else { return r.why ?? "it didn't work" }
                                                 history.cleaned(entry, to: text)
                                                 NSPasteboard.general.clearContents()
                                                 NSPasteboard.general.setString(text, forType: .string)
                                                 return nil
                                             })
                            }
                        }
                    }
                }
                HStack {
                    Text("Kept on this Mac for \(DictationHistory.keepDays) days.").font(.system(size: 12)).foregroundStyle(Theme.faint)
                    Spacer()
                    Button("Clear history") { confirmClear = true }
                        .buttonStyle(.plain).font(.system(size: 13)).foregroundStyle(Theme.muted)
                }
                .padding(.top, 8)
                .confirmationDialog("Clear everything you've dictated?", isPresented: $confirmClear) {
                    Button("Clear history", role: .destructive) { history.clear() }
                } message: {
                    Text("This removes the history from this Mac. It can't be undone.")
                }
            }
        }
    }

    @ViewBuilder private var empty: some View {
        if !settings.dictationHistory {
            Empty(icon: "clock.badge.xmark", text: "History is off, so nothing you dictate is kept.")
            HStack { Spacer(); RoundButton(title: "Turn it on in Settings", icon: "gearshape", action: openSettings); Spacer() }
        } else {
            VStack(alignment: .leading, spacing: 18) {
                Text("Nothing dictated yet").font(.system(size: 18, weight: .semibold))
                step(1, "Click where you want to type: an email, a chat, a document, a terminal.")
                step(2, tap ? "Tap \(keyName) on its own and talk. Genesis moves to the bottom of the screen while it listens."
                            : "Hold \(keyName) on its own and talk. Genesis moves to the bottom of the screen while it listens.")
                step(3, tap ? "Tap \(keyName) again. Your words are cleaned up and typed in, and they show up here too."
                            : "Let go. Your words are cleaned up and typed in, and they show up here too.")
            }
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text("\(n)").font(.system(size: 13, weight: .semibold)).frame(width: 26, height: 26)
                .background(Theme.cardHover, in: Circle())
            Text(text).font(.system(size: 14)).foregroundStyle(Theme.muted).padding(.top, 4)
        }
    }

    private var stats: some View {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let week = cal.date(byAdding: .day, value: -6, to: today) ?? today
        return HStack(spacing: 10) {
            stat("\(history.words(since: today).formatted())", "words today")
            stat("\(history.words(since: week).formatted())", "words this week")
            stat("\(history.entries.count.formatted())", history.entries.count == 1 ? "dictation" : "dictations")
        }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.system(size: 22, weight: .semibold))
            Text(label).font(.system(size: 12)).foregroundStyle(Theme.muted)
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var filtered: [DictationHistory.Entry] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return history.entries }
        return history.entries.filter { $0.text.lowercased().contains(q) || $0.heard.lowercased().contains(q) || $0.app.lowercased().contains(q) }
    }

    private var groups: [(day: Date, entries: [DictationHistory.Entry])] {
        let cal = Calendar.current
        var out: [(day: Date, entries: [DictationHistory.Entry])] = []
        for e in filtered {
            let d = cal.startOfDay(for: e.at)
            if out.last?.day == d { out[out.count - 1].entries.append(e) } else { out.append((d, [e])) }
        }
        return out
    }

    private func dayTitle(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "Today" }
        if cal.isDateInYesterday(d) { return "Yesterday" }
        return d.formatted(.dateTime.weekday(.wide).month(.wide).day())
    }
}

private struct DictationRow: View {
    let entry: DictationHistory.Entry
    let remove: (DictationHistory.Entry) -> Void
    /// You fixed the text (the clean-up may learn from it).
    let correct: (DictationHistory.Entry, String) -> Void
    /// Run the clean-up again; nil when it worked, else why not.
    let cleanUp: (DictationHistory.Entry) async -> String?
    @State private var hover = false
    @State private var showHeard = false
    @State private var copied = false
    @State private var editing = false
    @State private var draft = ""
    @State private var cleaning = false
    @State private var cleanNote = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if editing {
                TextEditor(text: $draft)
                    .font(.system(size: 15)).scrollContentBackground(.hidden)
                    .frame(minHeight: 80).padding(8)
                    .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                HStack(spacing: 10) {
                    Spacer()
                    Button("Cancel") { editing = false }.buttonStyle(.plain).foregroundStyle(Theme.muted)
                    RoundButton(title: "Save", icon: "checkmark") {
                        correct(entry, draft)
                        editing = false
                    }
                }
                .font(.system(size: 13))
            } else {
                Text(entry.text).font(.system(size: 15)).lineSpacing(2).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let why = entry.notCleaned {
                HStack(spacing: 10) {
                    Label("Typed in as heard, not cleaned up (\(why))", systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                    Spacer()
                    if !cleanNote.isEmpty { Text(cleanNote).foregroundStyle(Theme.muted) }
                    action(cleaning ? "Cleaning up…" : "Clean up and copy", icon: "sparkles") {
                        guard !cleaning else { return }
                        cleaning = true
                        cleanNote = ""
                        Task {
                            if let err = await cleanUp(entry) { cleanNote = "Couldn't: \(err)" }
                            cleaning = false
                        }
                    }
                }
                .font(.system(size: 12))
            }
            if showHeard {
                VStack(alignment: .leading, spacing: 4) {
                    Text("What the Mac heard").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.faint)
                    Text(entry.heard).font(.system(size: 13)).foregroundStyle(Theme.muted).textSelection(.enabled)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            HStack(spacing: 10) {
                Text(entry.at.formatted(date: .omitted, time: .shortened))
                Text("·")
                Text(entry.app)
                if !entry.pasted {
                    Label("Not typed in: copy it from here", systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                }
                if entry.edited == true {
                    Text("·")
                    Text("Edited")
                }
                Spacer()
                if entry.tidied || entry.edited == true {
                    action(showHeard ? "Hide what was heard" : "What was heard", icon: "waveform") { showHeard.toggle() }
                }
                action("Edit", icon: "pencil") {
                    draft = entry.text
                    editing = true
                }
                action(copied ? "Copied" : "Copy", icon: copied ? "checkmark" : "doc.on.doc") { copy() }
                action("Remove", icon: "trash") { remove(entry) }
            }
            .font(.system(size: 12))
            .foregroundStyle(Theme.faint)
        }
        .padding(18)
        .background(hover ? Theme.cardHover : Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onHover { hover = $0 }
    }

    private func action(_ label: String, icon: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Label(label, systemImage: icon).labelStyle(.titleAndIcon)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(.white.opacity(hover ? 0.06 : 0), in: Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.muted)
        .opacity(hover || copied || showHeard ? 1 : 0.55)
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(entry.text, forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }
}

/// Words as rounded chips; your own have an ✕ to remove them.
private struct WordChips: View {
    let words: [String]
    let removable: Bool
    let remove: (String) -> Void

    var body: some View {
        FlowLayout(spacing: 8) {
            ForEach(words, id: \.self) { word in
                HStack(spacing: 6) {
                    Text(word).font(.system(size: 13, weight: .medium))
                    if removable {
                        Button { remove(word) } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                            .buttonStyle(.plain).foregroundStyle(Theme.muted)
                            .accessibilityLabel("Remove \(word)")
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(.white.opacity(removable ? 0.09 : 0.05), in: Capsule())
                .foregroundStyle(removable ? Theme.text : Theme.muted)
            }
        }
    }
}

/// Lays chips out in rows, wrapping to the next row when one is full.
/// Lays chips out in rows (used by the Dictation and Career pages).
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 600
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0 && x + s.width > width { x = 0; y += row + spacing; row = 0 }
            x += s.width + spacing
            row = max(row, s.height)
        }
        return CGSize(width: width, height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX && x + s.width > bounds.maxX { x = bounds.minX; y += row + spacing; row = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            row = max(row, s.height)
        }
    }
}
