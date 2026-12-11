import SwiftUI

/// Genesis on screen: a field of dots that re-forms for each state
/// (sphere at rest, ripples while listening, a swirl while thinking, a face while talking).
struct WidgetView: View {
    let model: Genesis
    static let size: CGFloat = 280
    /// Where the muted mark sits: up and to the right of the centre, just inside the circle's edge.
    static let mutedOffset: CGFloat = 80

    var body: some View {
        ZStack {
            // Near-invisible, but non-zero: macOS sends clicks on fully clear pixels to the window behind.
            Circle().fill(Color.black.opacity(0.006))
            DotsView(model: model)
            // Muted: a small mark at the upper right of the circle (still in view when the dots sit low on the screen).
            if model.muted && !model.dotsLeaving {
                Image(systemName: "speaker.slash.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: 24, height: 24)
                    .background(Color.black.opacity(0.6), in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.28), lineWidth: 1))
                    .offset(x: Self.mutedOffset, y: -Self.mutedOffset)
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
                    .allowsHitTesting(false)
                    .help("Muted \(model.mutedLabel)")
                    .accessibilityLabel("Genesis is muted \(model.mutedLabel)")
            }
            // Hover the dots: a small close button at the bottom of the circle (the click is DragOrTap's).
            if model.widgetHover && !model.dotsLeaving {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(Color.black.opacity(0.6), in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.28), lineWidth: 1))
                    .offset(y: DragOrTapView.closeBelow)
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
                    .allowsHitTesting(false)
                    .accessibilityLabel("Hide Genesis")
            }
        }
        .animation(.easeOut(duration: 0.16), value: model.widgetHover)
        .animation(.easeOut(duration: 0.2), value: model.muted)
        .frame(width: Self.size, height: Self.size)
        .opacity(model.state == .offline ? 0.7 : 1)
        .contentShape(Circle())
    }
}
