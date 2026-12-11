import SwiftUI

/// The glass card under the widget: what you said, what Genesis is saying or doing, and approval buttons.
struct CaptionView: View {
    @Bindable var model: Genesis
    @State private var draft = ""
    @FocusState private var focused: Bool
    @State private var replyHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.typing {
                TextField("Ask Genesis…", text: $draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .lineLimit(1...4)
                    .focused($focused)
                    .onSubmit { model.submit(text: draft); draft = "" }
                    .onAppear { focused = true }
                    .onExitCommand { model.dismissCaption() }
            }

            if !model.heard.isEmpty {
                Text(model.heard)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(3)
            }

            if !model.reply.isEmpty {
                ScrollView {
                    Text(LocalizedStringKey(model.reply))
                        .font(.system(size: 14))
                        .foregroundStyle(.white)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { replyHeight = $0 }
                }
                .scrollIndicators(.never)
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(max(replyHeight, 18), 190)) // hug short replies, scroll long ones
                .defaultScrollAnchor(.bottom)
            }

            if !model.activity.isEmpty {
                Label(model.activity, systemImage: "arrow.turn.down.right")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(2)
            }

            if let error = model.errorText {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Color(red: 1, green: 0.55, blue: 0.5))
            }

            if let approval = model.approval {
                ApprovalView(approval: approval) { model.decide($0) }
            }
        }
        .padding(14)
        .frame(width: 320, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(.white.opacity(0.18)))
        .environment(\.colorScheme, .dark)
    }
}

private struct ApprovalView: View {
    let approval: Approval
    let decide: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Genesis wants to run")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.6))
            Text(approval.detail)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.white)
                .lineLimit(4)
                .textSelection(.enabled)
            if let why = approval.why {
                Text(why).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
            }
            HStack(spacing: 8) {
                PillButton(title: "Allow", prominent: true) { decide("allow") }
                PillButton(title: "Always") { decide("always") }
                Spacer()
                PillButton(title: "Deny") { decide("deny") }
            }
        }
        .padding(10)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

private struct PillButton: View {
    let title: String
    var prominent = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .foregroundStyle(prominent ? .black : .white)
                .background(prominent ? Color(red: 0.36, green: 0.88, blue: 1) : .white.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}
