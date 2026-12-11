import AppKit
import SwiftUI

/// The Genesis bar (docs/launcher/mockups.html): the field, then results or a conversation, then a footer that says
/// what ↵ does. The ⌘K actions float over the bottom right.
struct BarView: View {
    @Bindable var model: BarModel
    @FocusState private var focus: Field?

    enum Field { case query, followUp, actions }

    private static let rowHeight: CGFloat = 42
    private static let headerHeight: CGFloat = 27
    private static let maxList: CGFloat = 470

    var body: some View {
        VStack(spacing: 0) {
            field
            Rectangle().fill(.white.opacity(0.08)).frame(height: 1)
            if model.mode == .search { results } else { conversation }
            footer
        }
        .frame(width: BarController.width)
        .frame(minHeight: model.showActions ? 480 : 0, alignment: .top)
        .overlay(alignment: .bottomTrailing) {
            if model.showActions {
                ActionPanel(model: model, focus: $focus).padding(.trailing, 10).padding(.bottom, 50)
                    .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .bottomTrailing)))
            }
        }
        .animation(.easeOut(duration: 0.12), value: model.showActions)
        .foregroundStyle(Color(white: 0.96))
        // Glass on the frame only: the system's HUD material behind, everything drawn on top of it.
        .background(Color(white: 0.1).opacity(0.62)) // calm: what's behind is only a hint
        .background(Glass())
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.12)))
        .fixedSize()
        .onChange(of: model.opened) { refocus() }
        .onChange(of: model.mode) { refocus() }
        .onChange(of: model.showActions) { refocus() }
        .onAppear { refocus() }
    }

    private func refocus() {
        focus = model.showActions ? .actions : model.mode == .search ? .query : .followUp
    }

    // MARK: The field

    @ViewBuilder private var field: some View {
        HStack(spacing: 12) {
            if model.mode == .search {
                Image(systemName: "magnifyingglass").font(.system(size: 17, weight: .medium)).foregroundStyle(.white.opacity(0.38))
                TextField("Ask Genesis, or search apps, files and commands…", text: $model.query)
                    .textFieldStyle(.plain).font(.system(size: 19)).focused($focus, equals: .query)
                if !model.query.trimmingCharacters(in: .whitespaces).isEmpty {
                    HStack(spacing: 6) { Caps(keys: ["⇥"]); Text("Ask") }.font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.38))
                }
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles").font(.system(size: 12, weight: .semibold))
                    Text("Genesis").font(.system(size: 13, weight: .semibold))
                }
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(BarTint.accent.colors[0].opacity(0.16), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .foregroundStyle(BarTint.accent.colors[0])
                Text(model.turns.first?.question ?? "").font(.system(size: 19)).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 8)
                HStack(spacing: 6) { Caps(keys: ["esc"]); Text(model.asking ? "Hide" : "Back") }.font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.38))
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 58)
    }

    // MARK: Results

    private var listHeight: CGFloat {
        var h: CGFloat = 14, last: String?
        for item in model.results {
            if !item.section.isEmpty && item.section != last { h += Self.headerHeight }
            last = item.section
            h += Self.rowHeight
        }
        return min(h, Self.maxList)
    }

    @ViewBuilder private var results: some View {
        if !model.results.isEmpty {
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(model.results.enumerated()), id: \.offset) { i, item in
                            if !item.section.isEmpty && (i == 0 || model.results[i - 1].section != item.section) {
                                Text(item.section).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.white.opacity(0.38))
                                    .padding(.horizontal, 10).frame(height: Self.headerHeight, alignment: .bottomLeading).padding(.bottom, 4)
                            }
                            Row(item: item, selected: i == model.selected, number: model.commandHeld && i < 9 ? i + 1 : nil)
                                .id(i)
                                .onTapGesture { model.selected = i; model.runSelected() }
                        }
                    }
                    .padding(.horizontal, 8).padding(.vertical, 7)
                }
                .scrollIndicators(.never)
                .frame(height: listHeight)
                .onChange(of: model.selected) { _, i in proxy.scrollTo(i) }
            }
        }
    }

    // MARK: A conversation with Genesis

    @ViewBuilder private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(Array(model.turns.enumerated()), id: \.element.id) { i, turn in
                        TurnView(turn: turn, showQuestion: i > 0, working: !turn.done)
                    }
                    if model.mode == .ask, let a = model.genesis.approval { ApprovalCard(approval: a) { model.decide($0) } }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.never)
            .frame(maxHeight: Self.maxList)
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: model.turns.last?.answer.count) { proxy.scrollTo("end", anchor: .bottom) }
            .onChange(of: model.turns.count) { proxy.scrollTo("end", anchor: .bottom) }
        }
        HStack(spacing: 10) {
            Image(systemName: "sparkles").font(.system(size: 13)).foregroundStyle(.white.opacity(0.38))
            TextField(model.asking ? "Genesis is answering…" : "Ask a follow-up…", text: $model.followUp)
                .textFieldStyle(.plain).font(.system(size: 13.5)).focused($focus, equals: .followUp)
            Caps(keys: ["↵"])
        }
        .padding(.horizontal, 12).frame(height: 40)
        .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.white.opacity(0.08)))
        .padding(.horizontal, 12).padding(.bottom, 12)
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                DotsMark().frame(width: 16, height: 16)
                Text(status).lineLimit(1)
            }
            .foregroundStyle(.white.opacity(0.62))
            Spacer()
            if model.mode == .search, let item = model.current {
                FooterAction(title: item.primary, keys: ["↵"], on: !model.showActions)
            } else if model.mode == .ask {
                FooterAction(title: "Copy", keys: ["⌘", "⇧", "C"], on: false)
                FooterAction(title: "Read aloud", keys: ["⌘", "R"], on: false)
            }
            Rectangle().fill(.white.opacity(0.12)).frame(width: 1, height: 16).padding(.horizontal, 4)
            FooterAction(title: "Actions", keys: ["⌘", "K"], on: model.showActions)
        }
        .font(.system(size: 12.5))
        .padding(.leading, 14).padding(.trailing, 10)
        .frame(height: 42)
        .background(.white.opacity(0.025))
        .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.08)).frame(height: 1) }
    }

    private var status: String {
        if !model.toast.isEmpty { return model.toast }
        guard model.mode == .ask, let t = model.turns.last else { return "Genesis" }
        if !t.done { return t.steps.last.map { "\($0)…" } ?? "Thinking…" }
        if let s = t.seconds { return "Answered in \(s < 10 ? String(format: "%.1f", s) : String(Int(s))) s" }
        return "Genesis"
    }
}

// MARK: - Pieces

/// The system's dark HUD material, blurring what's behind the window.
private struct Glass: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

private struct Row: View {
    let item: BarItem
    let selected: Bool
    let number: Int?

    var body: some View {
        HStack(spacing: 12) {
            BarIconView(icon: item.icon)
            Text(item.title).font(.system(size: 14)).lineLimit(1).layoutPriority(1)
            if item.live { Circle().fill(Color(red: 0.37, green: 0.83, blue: 0.55)).frame(width: 7, height: 7) }
            if !item.subtitle.isEmpty {
                Text(item.subtitle).font(.system(size: 13)).foregroundStyle(.white.opacity(0.62)).lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: 10)
            if let number { Caps(keys: ["⌘", "\(number)"]) } else if !item.kind.isEmpty {
                Text(item.kind).font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.38)).lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 42)
        .background(selected ? Color.white.opacity(0.09) : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .contentShape(Rectangle())
    }
}

struct BarIconView: View {
    let icon: BarIcon
    var size: CGFloat = 24

    var body: some View {
        switch icon {
        case .symbol(let name, let tint):
            if tint == .plain {
                Image(systemName: name).font(.system(size: size * 0.6)).foregroundStyle(.white.opacity(0.62)).frame(width: size, height: size)
            } else {
                Image(systemName: name).font(.system(size: size * 0.52, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: size, height: size)
                    .background(LinearGradient(colors: tint.colors, startPoint: .top, endPoint: .bottom), in: RoundedRectangle(cornerRadius: size / 4, style: .continuous))
            }
        case .path(let path):
            Image(nsImage: BarIcons.icon(for: path)).resizable().interpolation(.high).frame(width: size, height: size)
        case .dot(let color):
            Circle().fill(Color(nsColor: color)).frame(width: size * 0.42, height: size * 0.42).frame(width: size, height: size)
        }
    }
}

/// Finder icons, fetched once.
@MainActor
enum BarIcons {
    private static var cache: [String: NSImage] = [:]
    static func icon(for path: String) -> NSImage {
        if let i = cache[path] { return i }
        let i = NSWorkspace.shared.icon(forFile: path)
        i.size = NSSize(width: 48, height: 48)
        if cache.count > 600 { cache.removeAll() }
        cache[path] = i
        return i
    }
}

struct Caps: View {
    let keys: [String]
    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(keys.enumerated()), id: \.offset) { _, k in
                Text(k).font(.system(size: 11.5, weight: .medium)).foregroundStyle(.white.opacity(0.62))
                    .padding(.horizontal, 5).frame(minWidth: 20, minHeight: 20)
                    .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
        }
    }
}

private struct FooterAction: View {
    let title: String
    let keys: [String]
    let on: Bool
    var body: some View {
        HStack(spacing: 7) { Text(title); Caps(keys: keys) }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(on ? Color.white.opacity(0.09) : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .foregroundStyle(on ? Color(white: 0.96) : .white.opacity(0.62))
    }
}

/// The Genesis mark: a small sphere of dots, brighter at the front.
struct DotsMark: View {
    var body: some View {
        Canvas { ctx, size in
            let n = 40, golden = Double.pi * (3 - 5.0.squareRoot())
            let r = min(size.width, size.height) * 0.44, c = CGPoint(x: size.width / 2, y: size.height / 2)
            for i in 0..<n {
                let y = 1 - Double(i) / Double(n - 1) * 2, rad = (1 - y * y).squareRoot(), th = golden * Double(i) + 0.6
                let depth = (sin(th) * rad + 1) / 2
                let p = CGPoint(x: c.x + cos(th) * rad * r, y: c.y + y * r)
                let d = (0.022 + depth * 0.042) * size.width * 2
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d)), with: .color(.white.opacity(0.25 + depth * 0.75)))
            }
        }
    }
}

private struct TurnView: View {
    let turn: BarModel.Turn
    let showQuestion: Bool
    let working: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showQuestion {
                Text(turn.question).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white.opacity(0.62))
            }
            if !turn.steps.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(turn.steps.enumerated()), id: \.offset) { i, step in
                        HStack(spacing: 8) {
                            if working && i == turn.steps.count - 1 && turn.answer.isEmpty {
                                ProgressView().controlSize(.mini).frame(width: 13, height: 13)
                            } else {
                                Image(systemName: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(Color(red: 0.37, green: 0.83, blue: 0.55))
                            }
                            Text(step).font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.38)).lineLimit(1)
                        }
                    }
                }
            }
            if turn.answer.isEmpty && turn.error == nil && working && turn.steps.isEmpty {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Thinking…").foregroundStyle(.white.opacity(0.62)) }.font(.system(size: 13.5))
            }
            if !turn.answer.isEmpty {
                Text(Self.render(turn.answer)).font(.system(size: 14.5)).lineSpacing(3).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let e = turn.error { Label(e, systemImage: "exclamationmark.triangle").font(.system(size: 13)).foregroundStyle(.orange) }
        }
    }

    /// Brief markdown, as Genesis writes on a screen: bold, italics, code and links inline; lists as bullets; headings as bold lines.
    static func render(_ text: String) -> AttributedString {
        let lines = text.components(separatedBy: "\n").map { line -> String in
            var l = line
            if let r = l.range(of: #"^\s*[-*+]\s+"#, options: .regularExpression) { l.replaceSubrange(r, with: "•  ") }
            if let r = l.range(of: #"^#{1,6}\s+"#, options: .regularExpression) { l = "**" + l[r.upperBound...] + "**" }
            return l
        }
        let md = lines.joined(separator: "\n")
        return (try? AttributedString(markdown: md, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(md)
    }
}

private struct ApprovalCard: View {
    let approval: Approval
    let decide: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Genesis needs your yes", systemImage: "hand.raised").font(.system(size: 13, weight: .semibold)).foregroundStyle(.orange)
            Text(approval.detail).font(.system(size: 13.5)).fixedSize(horizontal: false, vertical: true)
            if let why = approval.why, !why.isEmpty { Text(why).font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.62)) }
            HStack(spacing: 8) {
                Button { decide("allow") } label: { HStack(spacing: 6) { Text("Allow"); Caps(keys: ["⌘", "↵"]) } }
                    .buttonStyle(.plain).padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Color(white: 0.96), in: RoundedRectangle(cornerRadius: 8, style: .continuous)).foregroundStyle(.black)
                Button("Always") { decide("always") }.buttonStyle(.plain).padding(.horizontal, 10).padding(.vertical, 5)
                    .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                Button { decide("deny") } label: { HStack(spacing: 6) { Text("Deny"); Caps(keys: ["⌘", "⌫"]) } }
                    .buttonStyle(.plain).padding(.horizontal, 10).padding(.vertical, 5)
                    .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .font(.system(size: 12.5, weight: .medium))
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.orange.opacity(0.25)))
    }
}

/// ⌘K: what you can do with the selected result (or the answer), most likely first, filterable.
private struct ActionPanel: View {
    @Bindable var model: BarModel
    var focus: FocusState<BarView.Field?>.Binding

    var body: some View {
        let list = model.filteredActions
        VStack(alignment: .leading, spacing: 0) {
            Text(model.mode == .ask ? "Answer" : model.current?.title ?? "")
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.38)).lineLimit(1)
                .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 6)
            ForEach(Array(list.enumerated()), id: \.element.id) { i, a in
                if let s = a.section, i == 0 || list[i - 1].section != s {
                    if i > 0 { Rectangle().fill(.white.opacity(0.08)).frame(height: 1).padding(.vertical, 5) }
                    Text(s).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.38)).padding(.horizontal, 15).padding(.vertical, 3)
                } else if a.destructive && i > 0 {
                    Rectangle().fill(.white.opacity(0.08)).frame(height: 1).padding(.vertical, 5)
                }
                HStack(spacing: 10) {
                    Image(systemName: a.symbol).font(.system(size: 13)).frame(width: 16)
                        .foregroundStyle(a.destructive ? Color(red: 1, green: 0.42, blue: 0.38) : .white.opacity(0.62))
                    Text(model.confirming == a.id ? "Press again to confirm" : a.title).font(.system(size: 13.5)).lineLimit(1)
                        .foregroundStyle(a.destructive ? Color(red: 1, green: 0.42, blue: 0.38) : Color(white: 0.96))
                    Spacer(minLength: 8)
                    if let s = a.shortcut { Caps(keys: s.caps) } else if i == 0 && model.mode == .search { Caps(keys: ["↵"]) }
                }
                .padding(.horizontal, 9).frame(height: 34)
                .background(i == model.actionSelected ? BarTint.accent.colors[0].opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .padding(.horizontal, 6)
                .contentShape(Rectangle())
                .onTapGesture { model.actionSelected = i; model.runSelected() }
            }
            if list.isEmpty { Text("No actions match").font(.system(size: 13)).foregroundStyle(.white.opacity(0.38)).padding(14) }
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(.white.opacity(0.38))
                TextField("Search actions…", text: $model.actionFilter).textFieldStyle(.plain).font(.system(size: 13)).focused(focus, equals: .actions)
            }
            .padding(.horizontal, 14).frame(height: 38)
            .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.08)).frame(height: 1) }
            .padding(.top, 6)
        }
        .frame(width: 318)
        .background(Color(white: 0.17).opacity(0.97), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(.white.opacity(0.12)))
        .shadow(color: .black.opacity(0.5), radius: 24, y: 12)
    }
}
