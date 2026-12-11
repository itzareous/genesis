import AppKit
import SwiftUI

// MARK: - The data (data/career/bio.json, written by the engine's career/bio.ts)

/// A Wikipedia-style profile of the owner, researched from their links and the public web, every fact cited.
struct CareerBio: Codable, Equatable {
    struct Row: Codable, Hashable { var label: String; var value: String }
    struct Section: Codable, Hashable { var heading: String; var paragraphs: [String] }
    struct Reference: Codable, Hashable { var n: Int; var title: String; var url: String }
    struct Unread: Codable, Hashable { var url: String; var why: String }
    struct Article: Codable, Equatable {
        var title: String
        var shortDescription: String
        var infobox: [Row]
        var lead: [String]
        var sections: [Section]
        var references: [Reference]
    }
    var status: String?
    var step: String?
    var error: String?
    var builtAt: String?
    var approved: Bool?
    var corrections: String?
    var article: Article?
    var unread: [Unread]?

    var building: Bool { status == "building" }

    /// The article as plain text, for Copy.
    var text: String {
        guard let a = article else { return "" }
        return ([
            "\(a.title)\n\(a.shortDescription)",
            a.infobox.map { "\($0.label): \($0.value)" }.joined(separator: "\n"),
            a.lead.joined(separator: "\n\n"),
        ] + a.sections.map { "\($0.heading)\n\n\($0.paragraphs.joined(separator: "\n\n"))" }
          + ["References\n" + a.references.map { "[\($0.n)] \($0.title)\($0.url.isEmpty ? "" : " \($0.url)")" }.joined(separator: "\n")])
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}

// MARK: - The card (Career › Profile, at the top)

struct BioCard: View {
    let model: Genesis
    let store: CareerStore
    @State private var fixing = false
    @State private var corrections = ""

    private var bio: CareerBio { store.bio }
    private var canResearch: Bool { store.profile != nil || !(store.typed?.allLinks.isEmpty ?? true) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if bio.building { researching }
            if let a = bio.article {
                ArticleView(article: a, builtAt: bio.builtAt)
                if let unread = bio.unread, !unread.isEmpty {
                    Text("Couldn't read: \(unread.map { "\(host($0.url)) (\($0.why))" }.joined(separator: "; ")). Anything only there is missing.")
                        .font(.system(size: 12)).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true)
                }
                controls
            } else if !bio.building {
                empty
            }
            if let e = bio.error, !e.isEmpty, !bio.building {
                Text(e).font(.system(size: 12)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(26).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var researching: some View {
        HStack(spacing: 12) {
            ProgressView().controlSize(.small)
            VStack(alignment: .leading, spacing: 2) {
                Text(bio.article == nil ? "Researching you…" : "Researching you again…").font(.system(size: 15, weight: .semibold))
                Text("\(bio.step ?? "Reading your links and searching the web…") This takes a few minutes; you can leave this page.")
                    .font(.system(size: 12)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: "book.closed").font(.system(size: 26)).foregroundStyle(Theme.muted)
            Text("Your profile, Wikipedia-style").font(.system(size: 20, weight: .semibold, design: .serif))
            Text("Genesis reads your links (below) and searches the public web for your work: launches, interviews, talks, open source, press. Then it writes an article about your career, every fact with its source. You check it; once it's right, Genesis uses it to understand your work and tailor your CVs. Public pages only, and nothing private.")
                .font(.system(size: 13)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            HStack {
                RoundButton(title: "Research me", icon: "sparkle.magnifyingglass") { model.careerBio("build") }
                    .disabled(!canResearch).opacity(canResearch ? 1 : 0.5)
                if !canResearch { Text("Add a link or your resume first, so Genesis knows which person is you.").font(.system(size: 12)).foregroundStyle(Theme.faint) }
            }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider().overlay(Color.white.opacity(0.08))
            Toggle(isOn: Binding(get: { bio.approved == true }, set: { model.careerBio("approve", ["on": $0]) })) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("It's right: use it for my CVs and applications").font(.system(size: 14))
                    Text(bio.approved == true
                         ? "The crew uses it for emphasis and public work worth mentioning, never to add a job your resume doesn't have."
                         : "Until you say so, it's only shown here.")
                        .font(.system(size: 12)).foregroundStyle(Theme.muted)
                }
            }
            .toggleStyle(.switch)
            if fixing {
                Text("What's wrong, or what should be left out? Genesis follows this every time it researches you.").font(.system(size: 13, weight: .medium))
                TextEditor(text: $corrections).font(.system(size: 13)).scrollContentBackground(.hidden).frame(minHeight: 70).padding(6)
                    .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                HStack {
                    RoundButton(title: "Save and research again", icon: "arrow.clockwise") {
                        model.careerBio("corrections", ["text": corrections])
                        model.careerBio("build")
                        fixing = false
                    }
                    .disabled(bio.building)
                    Button("Cancel") { fixing = false }.buttonStyle(.plain).foregroundStyle(Theme.muted)
                }
            } else {
                HStack(spacing: 14) {
                    RoundButton(title: "Research again", filled: false, icon: "arrow.clockwise") { model.careerBio("build") }
                        .disabled(bio.building).opacity(bio.building ? 0.5 : 1)
                    Button { corrections = bio.corrections ?? ""; fixing = true } label: { Label("Something wrong?", systemImage: "exclamationmark.bubble") }
                        .buttonStyle(.plain).foregroundStyle(Theme.muted)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(bio.text, forType: .string)
                    } label: { Label("Copy", systemImage: "doc.on.doc") }
                        .buttonStyle(.plain).foregroundStyle(Theme.muted)
                    Spacer()
                }
                .font(.system(size: 13, weight: .medium))
            }
        }
    }

    private func host(_ s: String) -> String {
        URL(string: s.contains("://") ? s : "https://\(s)")?.host?.replacingOccurrences(of: "www.", with: "") ?? s
    }
}

// MARK: - The article

private let linkBlue = Color(red: 0.52, green: 0.69, blue: 1.0)

private struct ArticleView: View {
    let article: CareerBio.Article
    let builtAt: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(article.title).font(.system(size: 30, weight: .regular, design: .serif))
            Rectangle().fill(Color.white.opacity(0.18)).frame(height: 1).padding(.top, 6)
            Text("From Genesis, researched from public sources\(built.map { " · \($0)" } ?? "")")
                .font(.system(size: 12)).italic().foregroundStyle(Theme.muted).padding(.top, 6)
            if !article.shortDescription.isEmpty {
                Text(article.shortDescription).font(.system(size: 12)).foregroundStyle(Theme.faint).padding(.top, 2)
            }
            HStack(alignment: .top, spacing: 22) {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(article.lead.enumerated()), id: \.offset) { _, p in paragraph(p) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !article.infobox.isEmpty { infobox.frame(width: 250) }
            }
            .padding(.top, 14)
            ForEach(article.sections, id: \.self) { s in
                VStack(alignment: .leading, spacing: 10) {
                    Text(s.heading).font(.system(size: 21, weight: .regular, design: .serif))
                    Rectangle().fill(Color.white.opacity(0.14)).frame(height: 1)
                    ForEach(Array(s.paragraphs.enumerated()), id: \.offset) { _, p in paragraph(p) }
                }
                .padding(.top, 20)
            }
            if !article.references.isEmpty { references.padding(.top, 20) }
        }
        .textSelection(.enabled)
    }

    private var built: String? {
        guard let s = builtAt, let d = ISO8601DateFormatter.withFraction.date(from: s) ?? ISO8601DateFormatter().date(from: s) else { return nil }
        return d.formatted(date: .abbreviated, time: .omitted)
    }

    private var infobox: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(article.title).font(.system(size: 15, weight: .semibold, design: .serif)).frame(maxWidth: .infinity).padding(10)
                .background(Color.white.opacity(0.06))
            ForEach(article.infobox, id: \.self) { r in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(r.label).font(.system(size: 12, weight: .semibold)).frame(width: 82, alignment: .leading)
                    Text(cited(r.value, size: 12)).font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                Rectangle().fill(Color.white.opacity(0.06)).frame(height: 1)
            }
        }
        .background(Color.white.opacity(0.03))
        .overlay(Rectangle().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
    }

    private var references: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("References").font(.system(size: 21, weight: .regular, design: .serif))
            Rectangle().fill(Color.white.opacity(0.14)).frame(height: 1)
            ForEach(article.references, id: \.self) { r in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(r.n).").font(.system(size: 12)).foregroundStyle(Theme.muted).frame(width: 22, alignment: .trailing)
                    if let url = link(r.url) {
                        Link(destination: url) { Text(r.title).font(.system(size: 12)).foregroundStyle(linkBlue).multilineTextAlignment(.leading) }
                            .help(r.url)
                    } else {
                        Text(r.title).font(.system(size: 12)).italic()
                    }
                }
            }
        }
    }

    private func paragraph(_ p: String) -> some View {
        Text(cited(p, size: 14.5)).font(.system(size: 14.5, design: .serif)).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
    }

    /// "[3]" shown small and raised, and linked to its source when it has one.
    private func cited(_ s: String, size: CGFloat) -> AttributedString {
        var out = AttributedString(s)
        let ns = s as NSString
        guard let re = try? NSRegularExpression(pattern: #"\[(\d+)\]"#) else { return out }
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed() {
            guard let r = Range(m.range, in: s), let ar = Range(r, in: out), let n = Int(ns.substring(with: m.range(at: 1))) else { continue }
            var cite = AttributedString(ns.substring(with: m.range))
            cite.font = .system(size: size * 0.68)
            cite.baselineOffset = size * 0.38
            cite.foregroundColor = linkBlue
            if let ref = article.references.first(where: { $0.n == n }), let url = link(ref.url) { cite.link = url }
            out.replaceSubrange(ar, with: cite)
        }
        return out
    }

    private func link(_ s: String) -> URL? {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return nil }
        return URL(string: t.contains("://") ? t : "https://\(t)")
    }
}
