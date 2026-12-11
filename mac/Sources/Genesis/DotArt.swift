import AppKit
import simd

/// Something for the dots to become: short text, an icon, a progress ring, or a live countdown.
struct DotDisplay: Equatable {
    var id = UUID()
    var text: String?
    var icon: String?      // a friendly name ("rain", "check") or an SF Symbol name
    var progress: Double?  // 0...1, drawn as a ring
    var countdownTo: Date? // the text becomes the time left, the ring empties
    var countdownTotal: TimeInterval = 0
    var until: Date

    /// What's on screen right now (a countdown changes every second).
    func frame(at now: Date) -> (text: String?, progress: Double?) {
        guard let end = countdownTo else { return (text, progress) }
        let left = max(0, end.timeIntervalSince(now))
        let s = Int(left.rounded(.up))
        let label = s >= 60 ? String(format: "%d:%02d", s / 60, s % 60) : "\(s)"
        return (label, countdownTotal > 0 ? left / countdownTotal : nil)
    }
}

/// Draws a display into a small hidden image and turns its lit pixels into dot positions (-1…1, y up).
enum DotArt {
    private static let size = 240

    /// Friendly names Genesis can use, mapped to SF Symbols.
    static let icons: [String: String] = [
        "sun": "sun.max.fill", "clear": "sun.max.fill", "partly cloudy": "cloud.sun.fill", "cloud": "cloud.fill",
        "cloudy": "cloud.fill", "rain": "cloud.rain.fill", "drizzle": "cloud.drizzle.fill", "storm": "cloud.bolt.rain.fill",
        "thunder": "cloud.bolt.fill", "fog": "cloud.fog.fill", "snow": "snowflake", "wind": "wind", "moon": "moon.stars.fill",
        "night": "moon.stars.fill", "check": "checkmark", "done": "checkmark", "cross": "xmark", "no": "xmark",
        "mail": "envelope.fill", "email": "envelope.fill", "calendar": "calendar", "clock": "clock.fill", "timer": "timer",
        "alarm": "alarm.fill", "heart": "heart.fill", "warning": "exclamationmark.triangle.fill", "music": "music.note",
        "star": "star.fill", "bolt": "bolt.fill", "battery": "battery.100", "phone": "iphone", "laptop": "laptopcomputer",
        "home": "house.fill", "car": "car.fill", "fire": "flame.fill", "thumbs up": "hand.thumbsup.fill",
        "money": "banknote.fill", "chart": "chart.line.uptrend.xyaxis", "location": "location.fill", "wifi": "wifi",
        "lock": "lock.fill", "bell": "bell.fill", "gift": "gift.fill", "coffee": "cup.and.saucer.fill", "play": "play.fill",
    ]

    static func points(text: String?, icon: String?, progress: Double?, count: Int) -> [SIMD3<Float>] {
        let n = size
        guard let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return [] }
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: n, height: n))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        defer { NSGraphicsContext.restoreGraphicsState() }

        let full = CGRect(x: 0, y: 0, width: n, height: n)
        let hasText = !(text ?? "").isEmpty
        let symbol = icon.flatMap { icons[$0.lowercased()] ?? $0 }
        let image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }

        // A ring around everything for progress and countdowns.
        var inner = full
        if let progress {
            let p = max(0, min(1, progress))
            ctx.setStrokeColor(gray: 1, alpha: 1)
            ctx.setLineWidth(16)
            ctx.setLineCap(.round)
            let start = CGFloat.pi / 2
            ctx.addArc(center: CGPoint(x: n / 2, y: n / 2), radius: CGFloat(n) * 0.43, startAngle: start,
                       endAngle: start - CGFloat(p) * 2 * .pi, clockwise: true)
            ctx.strokePath()
            inner = full.insetBy(dx: CGFloat(n) * 0.2, dy: CGFloat(n) * 0.2)
        }

        // Icon above, text below (or whichever one there is, filling the space).
        let iconBox: CGRect?
        let textBox: CGRect?
        switch (image != nil, hasText) {
        case (true, true):
            iconBox = CGRect(x: inner.minX, y: inner.midY - inner.height * 0.02, width: inner.width, height: inner.height * 0.5)
            textBox = CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: inner.height * 0.45)
        case (true, false): iconBox = inner.insetBy(dx: inner.width * 0.06, dy: inner.height * 0.06); textBox = nil
        case (false, true): iconBox = nil; textBox = inner
        default: iconBox = nil; textBox = nil
        }

        if let image, let box = iconBox {
            // Use the symbol's shape as a stencil and fill it white.
            let config = NSImage.SymbolConfiguration(pointSize: box.height, weight: .bold)
            let sym = image.withSymbolConfiguration(config) ?? image
            let scale = min(box.width / sym.size.width, box.height / sym.size.height)
            let w = sym.size.width * scale, h = sym.size.height * scale
            let rect = CGRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h)
            var proposed = CGRect(origin: .zero, size: sym.size)
            if let mask = sym.cgImage(forProposedRect: &proposed, context: nil, hints: nil) {
                ctx.saveGState()
                ctx.clip(to: rect, mask: mask)
                ctx.setFillColor(gray: 1, alpha: 1)
                ctx.fill(rect)
                ctx.restoreGState()
            }
        }

        if let text, hasText, let box = textBox {
            var fontSize = box.height * 0.9
            var attributed: NSAttributedString
            repeat {
                let font = NSFont.systemFont(ofSize: fontSize, weight: .heavy)
                attributed = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.white])
                fontSize *= 0.9
            } while attributed.size().width > box.width * 0.96 && fontSize > 8
            let s = attributed.size()
            attributed.draw(at: CGPoint(x: box.midX - s.width / 2, y: box.midY - s.height / 2 + s.height * 0.08))
        }

        // Every lit pixel is somewhere a dot can sit.
        guard let data = ctx.data else { return [] }
        let pixels = data.bindMemory(to: UInt8.self, capacity: n * n)
        var lit: [SIMD2<Float>] = []
        lit.reserveCapacity(n * n / 3)
        for y in 0..<n {
            for x in 0..<n where pixels[y * n + x] > 110 {
                // Bitmap rows run top to bottom.
                lit.append(SIMD2(Float(x) / Float(n) * 2 - 1, 1 - Float(y) / Float(n) * 2))
            }
        }
        guard !lit.isEmpty else { return [] }
        // Same shuffle every time, so a countdown re-drawing each second doesn't make every dot jump.
        var rng = SeededRandom(seed: 7)
        lit.shuffle(using: &rng)
        return (0..<count).map { i in
            let p = lit[i % lit.count]
            let jitter = Float(i / lit.count) * 0.004 // spare dots overlap a hair apart
            return SIMD3(p.x + jitter, p.y - jitter, Float((i * 7919) % 100) / 100 * 0.08 - 0.04)
        }
    }
}

/// A tiny deterministic random source (for stable dot assignments).
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
