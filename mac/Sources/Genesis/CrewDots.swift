import SwiftUI

/// A crew member as a small live cloud of dots, in the spirit of Genesis's own dots:
/// - idle: a calm sphere, slowly turning, breathing a little;
/// - working: the sphere spins faster and swirls, like Genesis thinking;
/// - waiting for you: a warm yellow pulse (an answer, a yes, or a hand-off to check).
/// Drawn with Canvas on the GPU-backed layer; ~160 dots, cheap enough for a page of them.
struct CrewDots: View {
    enum Mood: Equatable { case idle, working, waiting }
    let mood: Mood
    var size: CGFloat = 44
    /// A stable seed per member, so each cloud has its own shape.
    var seed: String = ""

    private static let count = 160
    private static let golden = Float.pi * (3 - sqrt(5))

    var body: some View {
        TimelineView(.animation(minimumInterval: mood == .idle ? 1 / 20 : 1 / 50, paused: false)) { timeline in
            Canvas { ctx, canvas in
                let t = Float(timeline.date.timeIntervalSinceReferenceDate)
                draw(ctx, canvas, t)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func draw(_ ctx: GraphicsContext, _ canvas: CGSize, _ t: Float) {
        let n = Self.count
        let offset = Float(seed.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 9973 }) / 9973 * 6.28
        let spin: Float = mood == .working ? 0.9 : mood == .waiting ? 0.35 : 0.18
        let angle = t * spin + offset
        let breathe = 1 + 0.035 * sin(t * (mood == .waiting ? 3.2 : 1.1) + offset)
        let r = Float(min(canvas.width, canvas.height)) * 0.42 * breathe
        let cx = Float(canvas.width) / 2, cy = Float(canvas.height) / 2
        let pulse = mood == .waiting ? 0.55 + 0.45 * (0.5 + 0.5 * sin(t * 3.2)) : 1
        let dotBase = max(1.1, Float(size) / 34)

        for i in 0..<n {
            // Fibonacci sphere: evenly spread points.
            let fi = Float(i)
            let y = 1 - (fi + 0.5) / Float(n) * 2
            let ring = sqrt(max(0, 1 - y * y))
            var theta = Self.golden * fi
            var py = y
            // Working: a swirl that runs through the cloud, like Genesis's thinking swirl.
            if mood == .working {
                theta += 0.9 * sin(t * 1.7 + y * 3 + offset)
                py += 0.06 * sin(t * 2.3 + fi * 0.37)
            }
            let px = cos(theta) * ring, pz = sin(theta) * ring
            // Turn the sphere around its vertical axis, tilted a touch.
            let x1 = px * cos(angle) + pz * sin(angle)
            let z1 = -px * sin(angle) + pz * cos(angle)
            let tilt: Float = 0.35
            let y2 = py * cos(tilt) - z1 * sin(tilt)
            let z2 = py * sin(tilt) + z1 * cos(tilt)
            let depth = (z2 + 1) / 2 // 0 back … 1 front
            let sx = cx + x1 * r, sy = cy + y2 * r
            let d = CGFloat(dotBase * (0.55 + 0.75 * depth))
            let alpha = Double((0.18 + 0.82 * depth) * pulse)
            let colour: Color = switch mood {
            case .idle: Color(white: 0.78)
            case .working: Color(red: 0.72 + 0.28 * Double(depth), green: 0.86, blue: 1.0)
            case .waiting: Color(red: 1.0, green: 0.86, blue: 0.35)
            }
            ctx.fill(Path(ellipseIn: CGRect(x: CGFloat(sx) - d / 2, y: CGFloat(sy) - d / 2, width: d, height: d)),
                     with: .color(colour.opacity(alpha)))
        }
    }
}

/// "Crew at work": a live cloud for each member who's working or waiting for you, with what they're on.
struct CrewAtWork: View {
    struct Item: Identifiable {
        let id: String
        let name: String
        let mood: CrewDots.Mood
        let line: String
    }
    let items: [Item]
    let open: (String) -> Void

    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("At work now").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted)
                ScrollView(.horizontal) {
                    HStack(spacing: 14) {
                        ForEach(items) { item in
                            Button { open(item.id) } label: {
                                VStack(spacing: 10) {
                                    CrewDots(mood: item.mood, size: 104, seed: item.id)
                                    Text(item.name).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                                    Text(item.line).font(.system(size: 11.5)).foregroundStyle(item.mood == .waiting ? .yellow : Theme.muted)
                                        .lineLimit(2).multilineTextAlignment(.center)
                                }
                                .frame(width: 168)
                                .padding(.vertical, 14).padding(.horizontal, 10)
                                .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(item.name): \(item.line)")
                        }
                    }
                }
                .scrollIndicators(.never)
            }
        }
    }
}
