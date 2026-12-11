import MetalKit
import QuartzCore
import SwiftUI
import simd

/// Genesis's body: a few thousand dots that never go away, only re-form.
/// Each state is a formation (sphere, swirl, face...) and the dots fly between them on springs.
struct DotsView: NSViewRepresentable {
    let model: Genesis
    /// Adapt dot colour to the screen behind (the floating widget). Off = white dots (e.g. on the dashboard).
    var adaptive = true

    func makeCoordinator() -> DotRenderer { DotRenderer(model: model, adaptive: adaptive) }

    func makeNSView(context: Context) -> MTKView {
        let view = PassthroughMTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.layer?.isOpaque = false
        view.preferredFramesPerSecond = 60
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ view: MTKView, context: Context) {}
}

/// Lets clicks, drags and right-clicks fall through to the SwiftUI widget underneath. Also keeps the dots drawing: when
/// Genesis starts while no display is awake (a background wake at night, or early at login) the view's display link
/// never starts and the circle stays empty, so it restarts drawing when the screens wake or change, and whenever it's
/// on screen but hasn't drawn for a while.
final class PassthroughMTKView: MTKView {
    /// When the renderer last drew (set by DotRenderer.draw).
    var lastFrame: CFTimeInterval = 0
    private var watchdog: Timer?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        watchdog?.invalidate()
        watchdog = nil
        guard let window else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged), name: NSWindow.didChangeScreenNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(screensChanged), name: NSWorkspace.screensDidWakeNotification, object: nil)
        watchdog = Timer.scheduledTimer(timeInterval: 1, target: TimerTarget { [weak self] in self?.checkDrawing() },
                                        selector: #selector(TimerTarget.fire), userInfo: nil, repeats: true)
    }

    @objc private func screensChanged() { restartDrawing() }

    /// On screen and visible, but no frame for over 1.5 s: the display link has stopped.
    private func checkDrawing() {
        guard let window, window.isVisible, window.screen != nil, window.occlusionState.contains(.visible) else { return }
        if CACurrentMediaTime() - lastFrame > 1.5 { restartDrawing() }
    }

    private func restartDrawing() {
        isPaused = true
        isPaused = false
        draw()
    }
}

// MARK: - Renderer

/// What the dots react to, read from the app each frame.
struct DotDrive {
    var state: GenesisState = .offline
    var level: Float = 0
    var voiceLevel: Float = 0
    var attentive = false
    /// Dictation: Genesis is at the bottom of the screen as a bubble (working = the words are being finished).
    var bubble = false
    var bubbleWorking = false
    /// A crew member is working: a few dots gather into a small pulsing cluster just above the circle.
    var crew = false
    /// The pointer is over that cluster: it opens up a little (a click opens the Crew page).
    var crewHover = false
    /// Closing: every dot shoots up out of the top (towards the menu bar). Bumps of `arrival`: rain back down.
    var leaving = false
    var arrival = 0
}

final class DotRenderer: NSObject, MTKViewDelegate {
    private weak var model: Genesis?
    private var queue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private var buffer: MTLBuffer?
    private let field = DotField(count: 5000)
    private var last = CACurrentMediaTime()
    private var backdrop: Backdrop?
    private var shownKey = "" // what the dots are showing (DotDisplay id + current frame), to rebuild only on change
    private let adaptive: Bool

    init(model: Genesis, adaptive: Bool) {
        self.model = model
        self.adaptive = adaptive
    }

    func attach(to view: MTKView) {
        guard let device = view.device else { return }
        do {
            let library = try device.makeLibrary(source: Self.shader, options: nil)
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = library.makeFunction(name: "dot_vertex")
            desc.fragmentFunction = library.makeFunction(name: "dot_fragment")
            let color = desc.colorAttachments[0]!
            color.pixelFormat = view.colorPixelFormat
            color.isBlendingEnabled = true
            color.sourceRGBBlendFactor = .one // premultiplied "over"
            color.sourceAlphaBlendFactor = .one
            color.destinationRGBBlendFactor = .oneMinusSourceAlpha
            color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            pipeline = try device.makeRenderPipelineState(descriptor: desc)
        } catch {
            NSLog("Genesis dots: shader failed: \(error)")
            return
        }
        queue = device.makeCommandQueue()
        buffer = device.makeBuffer(length: MemoryLayout<DotVertex>.stride * field.count, options: .storageModeShared)
        if adaptive { MainActor.assumeIsolated {
            let backdrop = Backdrop()
            backdrop.onAvailability = { [weak model] on in model?.seesScreen = on }
            self.backdrop = backdrop
        } }
        view.delegate = self
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        let now = CACurrentMediaTime()
        let dt = Float(min(now - last, 1.0 / 20))
        last = now

        let (drive, luma): (DotDrive, [Float]?) = MainActor.assumeIsolated {
            (view as? PassthroughMTKView)?.lastFrame = now
            backdrop?.tick(view: view)
            guard let m = model else { return (DotDrive(), nil) }
            updateArt(m.display)
            return (DotDrive(state: m.state, level: m.level, voiceLevel: m.voiceLevel, attentive: m.hearing || m.followUp,
                             bubble: m.dictationShowing, bubbleWorking: m.dictationWorking, crew: m.crewWorking > 0,
                             crewHover: m.crewHover, leaving: m.dotsLeaving, arrival: m.dotsArrival),
                    m.seesScreen ? backdrop?.luma : nil)
        }
        field.step(dt: dt, drive: drive, backdrop: luma)

        guard let pipeline, let queue, let buffer,
              let pass = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let commands = queue.makeCommandBuffer(),
              let encoder = commands.makeRenderCommandEncoder(descriptor: pass)
        else { return }

        let scale = Float(view.window?.backingScaleFactor ?? 2)
        field.write(into: buffer.contents().bindMemory(to: DotVertex.self, capacity: field.count), pixelScale: scale,
                    halo: adaptive && luma == nil ? 1 : 0)

        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(buffer, offset: 0, index: 0)
        encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: field.count)
        encoder.endEncoding()
        commands.present(drawable)
        commands.commit()
    }

    /// Turn what Genesis wants to show into dot positions, only when it changes (a countdown: once a second).
    @MainActor private func updateArt(_ display: DotDisplay?) {
        guard let d = display, d.until > Date() else {
            if !shownKey.isEmpty {
                shownKey = ""
                field.show(nil)
            }
            return
        }
        let frame = d.frame(at: Date())
        // Rebuild when the words change (a countdown: once a second), not as the ring creeps: moving targets never settle.
        let key = "\(d.id)|\(frame.text ?? "")"
        guard key != shownKey else { return }
        let isNew = !shownKey.hasPrefix(d.id.uuidString)
        shownKey = key
        field.show(DotArt.points(text: frame.text, icon: d.icon, progress: frame.progress, count: field.count), burst: isNew)
    }

    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;

    struct Dot { float2 pos; float size; float alpha; float ink; float halo; float tint; float r; float g; float b; };
    struct VOut { float4 pos [[position]]; float size [[point_size]]; float alpha; float ink; float halo; float tint; float3 rgb; };

    vertex VOut dot_vertex(const device Dot* dots [[buffer(0)]], uint id [[vertex_id]]) {
        Dot d = dots[id];
        VOut o;
        o.pos = float4(d.pos, 0, 1);
        o.size = d.size;
        o.alpha = d.alpha;
        o.ink = d.ink;
        o.halo = d.halo;
        o.tint = d.tint;
        o.rgb = float3(d.r, d.g, d.b);
        return o;
    }

    fragment float4 dot_fragment(VOut in [[stage_in]], float2 pc [[point_coord]]) {
        float r = length(pc - 0.5) * 2.0;
        // With a halo, the dot is a smaller core inside a faint dark edge so it reads on any background.
        float core = in.alpha * smoothstep(mix(1.0, 0.62, in.halo), mix(0.45, 0.3, in.halo), r);
        float edge = in.halo * in.alpha * 0.3 * smoothstep(1.0, 0.7, r);
        float a = max(core, edge);
        float3 c = mix(float3(in.ink), in.rgb, in.tint); // ink 1 = white, 0 = black; tint = a colour of its own
        return float4(c * core, a); // premultiplied
    }
    """
}

/// One dot of the baked head: position (head height 2, centred), surface normal,
/// how much it belongs to the face (vs skull and neck), and surface shape (+ bump, - hollow).
struct HeadDot {
    var pos: SIMD3<Float>
    var normal: SIMD3<Float>
    var face: Float
    var shape: Float

    static func load() -> [HeadDot] {
        guard let url = Bundle.main.url(forResource: "head", withExtension: "bin"),
              let data = try? Data(contentsOf: url) else { return [] }
        let floats = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        return stride(from: 0, to: floats.count - 7, by: 8).map { k in
            HeadDot(pos: SIMD3(floats[k], floats[k + 1], floats[k + 2]),
                    normal: SIMD3(floats[k + 3], floats[k + 4], floats[k + 5]),
                    face: floats[k + 6], shape: floats[k + 7])
        }
    }
}

/// Matches `struct Dot` in the shader (40 bytes).
struct DotVertex {
    var pos: SIMD2<Float>
    var size: Float
    var alpha: Float
    var ink: Float
    var halo: Float = 0
    /// How much of its own colour (r, g, b) the dot shows instead of plain ink (the listening colours).
    var tint: Float = 0
    var r: Float = 0
    var g: Float = 0
    var b: Float = 0
}

// MARK: - Simulation

/// The particles and their formations. Units: the resting sphere has radius 1; +z points at the viewer.
final class DotField {
    let count: Int
    private var p: [SIMD3<Float>]
    private var v: [SIMD3<Float>]
    private var role: [Float] // this frame's brightness from the formation (0...1)
    /// Per-dot random numbers, fixed for life: personality for speed, size, twinkle and role.
    private let seed: [SIMD4<Float>]
    /// Evenly spread points on the unit sphere.
    private let sphere: [SIMD3<Float>]
    /// The speaking face: dots baked from a CC0 human head (scripts/bake-head.py), with normals for lighting.
    private let head: [HeadDot] = HeadDot.load()

    private var t: Float = 0
    private var art: [SIMD3<Float>] = []
    private var spin: Float = 0
    private var mode: GenesisState = .offline
    private var level: Float = 0
    private var mouth: Float = 0
    private var nextBlink: Float = 3
    private var blink: Float = 1 // eye openness
    /// Dictation: at the bottom of the screen as a bubble, and how much of the listening colours show (eased).
    private var bubble = false
    private var bubbleWorking = false
    private var tint: Float = 0
    /// The crew cluster: how far it has gathered (eased 0…1), and which dots form it (the topmost of the sphere).
    private var crewMix: Float = 0
    private var crewHover: Float = 0
    private static let crewDots = 16
    /// The cluster's centre (above the sphere, a little forward), and the projection write() uses: shared with the
    /// widget's click area (crewCentreAbove), so what you see and what you can click stay in the same place.
    static let crewCentre = SIMD3<Float>(0, 1.12, 0.6)
    static let camera: Float = 3.5
    static let fit: Float = 0.62
    /// How far above the widget's centre the cluster sits, in points, for a widget of this half-size.
    static func crewCentreAbove(halfSize: CGFloat) -> CGFloat {
        let persp = camera / (camera - crewCentre.z)
        return CGFloat(crewCentre.y * persp * fit) * halfSize
    }
    private var leaving = false
    private var arrival = 0
    /// Where the dots gather when closing (sphere units): near the top of the view, still inside it.
    static let leavePoint = SIMD3<Float>(0, 1.25, 0.3)
    /// How far above the widget's centre that point shows, in points (the panel lines it up with the menu bar icon).
    static func leavePointAbove(halfSize: CGFloat) -> CGFloat {
        CGFloat(leavePoint.y * camera / (camera - leavePoint.z) * fit) * halfSize
    }
    /// Whether the cluster is out (for the click area): gathered more than half way.
    private(set) var crewShowing = false
    /// Dot colour per backdrop cell, eased towards the screen behind: 1 = white, 0 = black.
    private var ink = [Float](repeating: 1, count: Backdrop.grid * Backdrop.grid)

    init(count: Int) {
        self.count = count
        var rng = SystemRandomNumberGenerator()
        seed = (0..<count).map { _ in
            SIMD4(Float.random(in: 0...1, using: &rng), Float.random(in: 0...1, using: &rng),
                  Float.random(in: 0...1, using: &rng), Float.random(in: 0...1, using: &rng))
        }
        let golden = Float.pi * (3 - Float(5).squareRoot())
        sphere = (0..<count).map { i in
            let y = 1 - (Float(i) + 0.5) / Float(count) * 2
            let r = (1 - y * y).squareRoot()
            let a = golden * Float(i)
            return SIMD3(cos(a) * r, y, sin(a) * r)
        }
        // Start scattered so the first formation visibly assembles.
        p = seed.map { s in SIMD3(s.x * 3 - 1.5, s.y * 3 - 1.5, s.z * 2 - 1) }
        v = Array(repeating: .zero, count: count)
        role = Array(repeating: 1, count: count)
    }

    func step(dt: Float, drive: DotDrive, backdrop: [Float]?) {
        t += dt
        let ease = min(1, dt * 5)
        for c in 0..<ink.count {
            // Light behind -> black dots; dark behind -> white. Without a screen sample, stay white.
            let target: Float = backdrop.map { 1 - smoothstep(0.4, 0.6, $0[c]) } ?? 1
            ink[c] += (target - ink[c]) * ease
        }
        if drive.state != mode {
            scatter(from: mode, to: drive.state)
            mode = drive.state
        }
        if drive.bubble != bubble {
            scatter(from: mode, to: drive.bubble ? .listening : mode) // the change of shape reads as motion
            bubble = drive.bubble
        }
        bubbleWorking = drive.bubbleWorking
        let coloured = bubble || (mode == .listening && art.isEmpty) // listening (Genesis, or dictation) glows in colour
        tint += ((coloured ? 1 : 0) - tint) * min(1, dt * (coloured ? 4 : 3))
        level += (drive.level - level) * min(1, dt * (drive.level > level ? 30 : 8)) // quick to rise, slower to settle

        let spinSpeed: Float = switch mode {
        case .thinking, .transcribing: 1.6
        case .booting: 1.0
        case .listening: 0.5
        default: 0.22
        }
        spin += dt * spinSpeed

        // Mouth: follows how loud Genesis's voice is at this instant.
        let talk: Float = mode == .speaking ? drive.voiceLevel : 0
        mouth += (talk - mouth) * min(1, dt * (talk > mouth ? 40 : 14))

        // Blink every few seconds.
        if t > nextBlink {
            let k = (t - nextBlink) / 0.16
            blink = k < 1 ? abs(1 - 2 * k) : 1
            if k >= 1 { nextBlink = t + 2.5 + Float.random(in: 0...3.5) }
        }

        // Closing: a kick upwards for every dot, a little each, so they stream out of the top rather than move as one.
        if drive.leaving && !leaving {
            for i in 0..<count {
                let s = seed[i]
                v[i] += SIMD3((s.y - 0.5) * 0.4, 1.5 + 2.5 * s.x, 0)
            }
        }
        leaving = drive.leaving
        // Shown again: start every dot above the circle so they rain back down into it.
        if drive.arrival != arrival {
            arrival = drive.arrival
            for i in 0..<count {
                let s = seed[i]
                p[i] = SIMD3((s.y - 0.5) * 0.5, 1.45 + s.x * 0.9, (s.z - 0.5) * 0.4) // just above the top edge
                v[i] = SIMD3(0, -2.2 - s.w, 0)
            }
        }

        // The crew cluster: gathers while a member works (not over the dictation bubble or a picture), then goes home.
        let crewOn = drive.crew && !bubble && art.isEmpty
        crewMix += ((crewOn ? 1 : 0) - crewMix) * min(1, dt * (crewOn ? 1.6 : 2.2))
        crewShowing = crewMix > 0.5
        let hoverOn = crewOn && drive.crewHover
        crewHover += ((hoverOn ? 1 : 0) - crewHover) * min(1, dt * 8)

        // Showing a picture (a ticking countdown especially): settle fast so each frame reads crisply.
        let stiffness: Float = leaving ? 4 : !art.isEmpty ? 3.2 : mode == .booting ? 0.55 : 1 // closing: gather fast
        for i in 0..<count {
            let s = seed[i]
            var (target, glow) = formation(i, s, attentive: drive.attentive)
            if leaving {
                // Up into a small bright point at the top of the view, which the panel carries into the menu bar icon.
                target = Self.leavePoint + SIMD3(s.y - 0.5, s.z - 0.5, 0) * 0.06
            } else if i < Self.crewDots, crewMix > 0.001 {
                let (spot, pulse) = crewSpot(i)
                target += (spot - target) * crewMix
                glow += (pulse - glow) * crewMix
            }
            role[i] = glow
            let k = (5 + 7 * s.x) * stiffness
            let damping = 2 * k.squareRoot() * 0.62 // a little overshoot: organic, not robotic
            v[i] += (target - p[i]) * k * dt - v[i] * damping * dt
            p[i] += v[i] * dt
        }
    }

    /// Where crew-cluster dot i sits: a tiny ball centred just above the circle, slowly turning and gently breathing
    /// (brightness and size over about 2.5 s). Returns its place and brightness.
    private func crewSpot(_ i: Int) -> (SIMD3<Float>, Float) {
        let breath = 0.5 + 0.5 * sin(t * 2 * .pi / 2.5) // 0…1
        let golden = Float.pi * (3 - Float(5).squareRoot())
        let y = 1 - (Float(i) + 0.5) / Float(Self.crewDots) * 2
        let r = (1 - y * y).squareRoot()
        let a = golden * Float(i) + t * 0.6
        // Opens up when the pointer is over it.
        let radius: Float = (0.05 + 0.012 * breath) * (1 + 0.7 * crewHover)
        return (Self.crewCentre + SIMD3(cos(a) * r, y, sin(a) * r) * radius, 0.7 + 0.3 * breath + 0.2 * crewHover)
    }

    /// When the state changes, kick the dots outward so the change reads as motion.
    private func scatter(from old: GenesisState, to new: GenesisState) {
        let strength: Float = switch new {
        case .speaking, .thinking: 1.4
        case .idle where old == .speaking: 0.6
        case .listening: 0.9
        default: 0.5
        }
        for i in 0..<count {
            let s = seed[i]
            let dir = simd_normalize(p[i] + SIMD3(s.y - 0.5, s.z - 0.5, s.w - 0.5) * 0.8 + SIMD3(0, 0, 0.001))
            v[i] += dir * strength * (0.4 + s.w)
        }
    }

    /// Where dot i wants to be right now, and how bright it should be.
    /// Show a picture made of dots (DotArt), or nil to go back to the usual formations.
    func show(_ points: [SIMD3<Float>]?, burst: Bool = true) {
        art = points ?? []
        guard burst else { return }
        for i in 0..<count {
            let s = seed[i]
            let dir = simd_normalize(p[i] + SIMD3(s.y - 0.5, s.z - 0.5, s.w - 0.5) * 0.8 + SIMD3(0, 0, 0.001))
            v[i] += dir * 0.9 * (0.4 + s.w)
        }
    }

    private func formation(_ i: Int, _ s: SIMD4<Float>, attentive: Bool) -> (SIMD3<Float>, Float) {
        let base = sphere[i]
        let shimmer = SIMD3(sin(t * 1.3 + s.x * 40), sin(t * 1.1 + s.y * 40), sin(t * 0.9 + s.z * 40)) * 0.012
        if bubble { return bubbleShape(i, s, base: base) }
        if !art.isEmpty {
            // Showing something: hold the shape, facing you, with a gentle sway so it still feels alive.
            let target = rotateY(art[i % art.count], 0.12 * sin(t * 0.7))
            return (target + shimmer * 0.35, 1)
        }

        switch mode {
        case .offline:
            // Asleep: a dim flat grid.
            let cols = Int(Float(count).squareRoot())
            let x = Float(i % cols) / Float(cols - 1) * 2 - 1
            let y = Float(i / cols) / Float(count / cols) * 2 - 1
            return (SIMD3(x * 0.72, y * 0.72, 0), 0.35)

        case .idle, .booting:
            let breathe: Float = 0.9 + 0.02 * sin(t * 1.4) + (attentive ? 0.06 : 0)
            return (rotateY(base * breathe, spin) + shimmer, attentive ? 1 : 0.85)

        case .listening:
            // Listening: the sphere becomes something softer and alive: broad folds roll across its surface and fold
            // over each other, deepening as you speak (a fabric of dots, not a ball).
            return (rotateY(folded(base, depth: 0.75 + 0.55 * level), spin) + shimmer * (0.6 + 2 * level), 0.85 + 0.15 * level)

        case .thinking, .transcribing:
            if s.x < 0.55 {
                // A dense core churning on itself...
                let r: Float = 0.5 * (0.5 + 0.5 * s.w)
                let churn = SIMD3(sin(t * 3.1 + s.y * 12), sin(t * 2.7 + s.z * 12), sin(t * 2.3 + s.w * 12)) * 0.07
                return (rotateY(rotateX(base * r, spin * 1.7), spin * 2.4) + churn, 1)
            }
            // ...inside a slow, faint halo.
            let r: Float = 1.0 + 0.12 * s.y
            return (rotateY(base * r, -spin * 0.3) + shimmer, 0.45)

        case .speaking:
            return head.isEmpty ? face(i, s, base: base, shimmer: shimmer) : hologram(i, s, shimmer: shimmer)
        }
    }

    /// The sphere with slow, broad folds: three travelling waves in different directions, so creases form, drift and
    /// fold over each other. `depth` deepens them (your voice).
    private func folded(_ base: SIMD3<Float>, depth: Float) -> SIMD3<Float> {
        let a = simd_normalize(SIMD3<Float>(0.8, 0.5, 0.3)), b = simd_normalize(SIMD3<Float>(-0.3, 0.9, 0.4)),
            c = simd_normalize(SIMD3<Float>(0.2, -0.4, 0.9))
        let fold = 0.11 * sin(simd_dot(base, a) * 2.6 + t * 0.9)
            + 0.075 * sin(simd_dot(base, b) * 4.3 - t * 1.25 + 1.7)
            + 0.05 * sin(simd_dot(base, c) * 6.1 + t * 1.6 + 0.6)
        // A gentle twist, so the folds lean like cloth rather than ripple like water.
        let twisted = rotateY(base, 0.35 * sin(base.y * 2.2 + t * 0.7))
        return twisted * (0.88 + fold * depth) // at most ~1.2 across, the sphere's usual size: never clipped by the frame
    }

    /// Dictation: every dot gathers at the bottom of the screen into a soft cloud: thick in the middle, thinning out to
    /// uneven edges, each dot drifting a little so it flows like something liquid. It swells and ripples with your
    /// voice, and churns gently while the words are finished. (Not a shell: a shell's edge bunches into an outline.)
    private func bubbleShape(_ i: Int, _ s: SIMD4<Float>, base: SIMD3<Float>) -> (SIMD3<Float>, Float) {
        // Box–Muller from two fixed seeds: most dots near the middle, fewer and fewer further out.
        let mag = (-2 * log(max(1e-4, s.x))).squareRoot()
        var gx = min(2.6, max(-2.6, mag * cos(2 * .pi * s.y)))
        var gy = min(2.6, max(-2.6, mag * sin(2 * .pi * s.y)))
        let spread = (gx * gx + gy * gy).squareRoot()
        // Each dot wanders slowly around its place (faster near the edges, where it's freer).
        let wander: Float = 0.22 + 0.12 * min(1, spread / 2)
        gx += sin(t * (0.5 + 0.6 * s.z) + s.w * 20) * wander
        gy += cos(t * (0.45 + 0.5 * s.w) + s.z * 20) * wander
        if bubbleWorking {
            // A gentle churn while the words are finished: the cloud turns over on itself.
            let a = t * 2.4 / (1 + spread)
            (gx, gy) = (gx * cos(a) - gy * sin(a) * 0.35, gy * cos(a) + gx * sin(a) * 0.35)
        }
        let voice = bubbleWorking ? 0 : level
        let breathe: Float = 1 + 0.035 * sin(t * 1.8)
        let x = gx * 0.4 * breathe * (1 + 0.35 * voice)
        var y = gy * 0.115 * breathe * (1 + 1.1 * voice)
        if y < 0 { y *= 0.72 } // a flatter underside: it's resting at the bottom
        y += voice * 0.07 * sin(x * 7 - t * 9) // ripples running along it as you talk
        let z = (s.z - 0.5) * 0.3
        let jitter = SIMD3(sin(t * 29 + s.x * 60), sin(t * 23 + s.y * 60), 0) * (0.004 + 0.02 * voice)
        // Brighter where it's thick, fading at the edges, so there's no hard outline.
        let glow = exp(-spread * spread / 4.4)
        return (SIMD3(x, y, z) + jitter, 0.3 + 0.7 * glow)
    }

    /// The listening colours (from the owner's reference): cyan in the upper left through electric blue to violet
    /// and magenta in the lower right; nearer dots a touch brighter and cooler, farther ones deeper violet. The
    /// direction slowly turns and a soft wave runs through it, so the colour flows. x, y in clip space; z depth.
    private func listeningColour(_ x: Float, _ y: Float, _ z: Float) -> SIMD3<Float> {
        let turn = 0.35 * sin(t * 0.25)
        let along = (x * cos(0.8 + turn) - y * sin(0.8 + turn)) * 0.85 // upper left → lower right
        var k = 0.5 + along + 0.12 * sin(x * 6 + y * 4 - t * 1.1) - 0.18 * z
        k = max(0, min(1, k))
        let cyan = SIMD3<Float>(0.36, 0.86, 1.0), blue = SIMD3<Float>(0.24, 0.48, 1.0)
        let violet = SIMD3<Float>(0.58, 0.38, 1.0), magenta = SIMD3<Float>(0.93, 0.45, 0.96)
        let c: SIMD3<Float> = k < 0.4 ? cyan + (blue - cyan) * (k / 0.4)
            : k < 0.75 ? blue + (violet - blue) * ((k - 0.4) / 0.35)
            : violet + (magenta - violet) * ((k - 0.75) / 0.25)
        return c * (0.92 + 0.12 * max(0, z))
    }

    /// A holographic head, lit like Gideon: highlights on brow, nose, cheekbones and lips, shadowed sockets,
    /// a bright rim, and a stream of dots flowing down from the neck. The jaw drops as it talks.
    private func hologram(_ i: Int, _ s: SIMD4<Float>, shimmer: SIMD3<Float>) -> (SIMD3<Float>, Float) {
        let yaw = 0.22 * sin(t * 0.37) + 0.08 * sin(t * 0.91)
        let pitch = 0.05 * sin(t * 0.53) - 0.03
        let lift: Float = 0.18

        guard i < head.count else {
            // The stream below the neck, narrowing to a point.
            let phase = (s.y + t * (0.16 + 0.12 * s.z)).truncatingRemainder(dividingBy: 1)
            let y = -0.8 - 0.65 * phase
            let r = 0.3 * (1 - phase) * (0.25 + 0.75 * s.w)
            let a = s.x * 2 * .pi + t * 0.4
            let glow = 0.55 * (1 - phase) * smoothstep(0, 0.3, phase)
            return (SIMD3(cos(a) * r, y, sin(a) * r), glow)
        }

        let h = head[i]
        var q = h.pos * 1.05
        // Jaw and lower lip drop with the mouth.
        let jaw = smoothstep(-0.44, -0.5, q.y) * (1 - smoothstep(0.28, 0.5, abs(q.x))) * smoothstep(-0.1, 0.25, q.z)
        q.y -= mouth * 0.075 * jaw
        q.z -= mouth * 0.02 * jaw
        q = rotateY(rotateX(q, pitch), yaw)
        q.y += lift
        let n = rotateY(rotateX(h.normal, pitch), yaw)

        let light = simd_normalize(SIMD3<Float>(0.15, 0.35, 0.92))
        let lambert = max(0, simd_dot(n, light))
        let facing = n.z
        let rim: Float = facing > -0.15 ? pow(1 - abs(facing), 3) : 0
        let shape = max(0.1, min(1.3, 0.55 + 0.6 * h.shape)) // bumps catch light, hollows fall into shadow
        var glow = (0.1 + 0.8 * lambert * lambert) * shape + 0.6 * rim
        if facing < -0.15 { glow = 0.05 } // the back of the head stays almost dark
        glow *= 0.5 + 0.5 * min(1, h.face * 1.5) // skull and neck quieter than the face
        glow *= smoothstep(-0.95, -0.55, q.y - lift) // neck fades into the stream
        return (q + shimmer * 0.25, min(1, glow * 1.7))
    }

    /// A face: a faint head, two eyes that blink, and a mouth that opens with speech.
    private func face(_ i: Int, _ s: SIMD4<Float>, base: SIMD3<Float>, shimmer: SIMD3<Float>) -> (SIMD3<Float>, Float) {
        let u = s.x
        if u < 0.58 {
            return (rotateY(base * 0.98, spin * 0.6) + shimmer, 0.42)
        }
        if u < 0.76 {
            // Eyes: soft ovals.
            let side: Float = u < 0.67 ? -1 : 1
            let r = s.y.squareRoot()
            let a = s.z * 2 * .pi
            let x = side * 0.34 + cos(a) * r * 0.12
            let y = 0.2 + sin(a) * r * 0.15 * max(blink, 0.08)
            return (SIMD3(x, y, 0.85) + shimmer * 0.5, 0.8)
        }
        // Mouth: an oval ring that opens and narrows as it talks, a gentle smile when closed.
        let a = s.y * 2 * .pi
        let width: Float = 0.36 - 0.08 * mouth
        let height: Float = 0.025 + 0.2 * mouth
        let thickness = (s.z - 0.5) * 0.025
        let x = cos(a) * (width + thickness)
        let smile = -0.06 * (1 - (x * x) / (width * width)) * (1 - mouth)
        let y = -0.3 + sin(a) * (height + thickness) + smile
        return (SIMD3(x, y, 0.85) + shimmer * 0.5, 0.75)
    }

    /// Projects the dots into clip space with a little perspective: nearer dots are bigger and brighter.
    func write(into out: UnsafeMutablePointer<DotVertex>, pixelScale: Float, halo: Float) {
        let camera = Self.camera
        let fit = Self.fit
        for i in 0..<count {
            let q = p[i]
            let s = seed[i]
            let persp = camera / (camera - max(min(q.z, 2), -2))
            let depth = max(0, min(1, (q.z + 1) / 2))
            let twinkle: Float = 0.78 + 0.22 * sin(t * (1 + 3 * s.w) + s.y * 30)
            var size: Float = mode == .speaking ? 0.95 + 0.9 * s.z : (s.w > 0.97 ? 2.6 : 0.75 + 0.8 * s.z)
            size *= (0.7 + 0.5 * depth) * persp * pixelScale * (1 + 0.3 * halo)
            let alpha = role[i] * (0.3 + 0.7 * depth) * twinkle
            let pos = SIMD2(q.x, q.y) * persp * fit
            let n = Backdrop.grid
            let col = max(0, min(n - 1, Int((pos.x + 1) / 2 * Float(n))))
            let row = max(0, min(n - 1, Int((1 - pos.y) / 2 * Float(n))))
            var dot = DotVertex(pos: pos, size: size, alpha: min(alpha, 1), ink: ink[row * n + col], halo: halo)
            if tint > 0.01 {
                let c = listeningColour(pos.x, pos.y, q.z)
                // Coloured dots are a little brighter, so the glow reads like the reference, not a haze (the dictation
                // cloud's are bigger too; the sphere keeps its usual dot size).
                dot.size *= 1 + (bubble ? 0.3 : 0.08) * tint
                dot.alpha = min(1, dot.alpha * (1 + (bubble ? 0.55 : 0.3) * tint))
                dot.tint = tint
                dot.r = c.x; dot.g = c.y; dot.b = c.z
            }
            if i < Self.crewDots, crewMix > 0.001 {
                // A clear sky blue, about twice a usual dot's size (more on hover), at full brightness, with a faint dark
                // edge so it stands apart from the circle on any background.
                dot.size *= 1 + (1.1 + 0.4 * crewHover) * crewMix
                dot.alpha = min(1, dot.alpha * (1 + 0.6 * crewMix))
                dot.halo = max(dot.halo, crewMix)
                dot.tint = max(dot.tint, crewMix)
                dot.r = 0.42; dot.g = 0.76; dot.b = 1.0
            }
            out[i] = dot
        }
    }

    private func smoothstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let k = max(0, min(1, (x - a) / (b - a)))
        return k * k * (3 - 2 * k)
    }

    private func rotateY(_ v: SIMD3<Float>, _ a: Float) -> SIMD3<Float> {
        SIMD3(v.x * cos(a) + v.z * sin(a), v.y, -v.x * sin(a) + v.z * cos(a))
    }

    private func rotateX(_ v: SIMD3<Float>, _ a: Float) -> SIMD3<Float> {
        SIMD3(v.x, v.y * cos(a) - v.z * sin(a), v.y * sin(a) + v.z * cos(a))
    }
}
