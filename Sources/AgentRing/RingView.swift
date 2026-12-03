import AppKit
import MetalKit
import QuartzCore
import RingCore

/// The ring, drawn with Metal so it costs almost nothing to run.
///
/// All 5,000 particles are one draw call. Each particle's position, twinkle and the travelling
/// sweep are worked out on the graphics chip with the same formulas as Resources/ring.html (the
/// browser demo), so it looks the same. The CPU only passes in the time, 24 times a second.
/// The status pill is a few Core Animation layers on top.
///
/// When an agent is done and you haven't seen it yet, a small inner ring (a defined edge with a
/// faint fill) takes over from the word "Done" a few seconds after it appears, like the dot in
/// the menu-bar icon, so you can tell from across the room. It doesn't just appear: about half its
/// particles peel off the big ring one by one and spiral in to their spots while the rest fade in
/// where they sit. (The flyers are the inner ring's own particles, so the big ring never thins.)
/// Once formed it doesn't spin: it breathes slowly, and each of its particles twinkles and wanders
/// a couple of points around its own spot.
final class RingView: NSView, MTKViewDelegate {
    static let gray  = SIMD3<Float>(200, 200, 196) / 255
    static let amber = SIMD3<Float>(255, 165, 60) / 255
    static let grayText  = NSColor(srgbRed: 190/255, green: 190/255, blue: 186/255, alpha: 1)
    static let amberText = NSColor(srgbRed: 225/255, green: 150/255, blue:  70/255, alpha: 1)
    static let fps = 24

    private let N = 5000          // ring particles
    private let M = 1150          // center dot particles (drawn only while the dot shows)
    private var dot: Float = 0
    private var dotTarget: Float = 0
    private var dotComing = false     // "Done" is on screen, the inner ring follows
    private var formAt: Float = -1e9  // when the inner ring started forming
    private static let formTime: Float = 6
    private var mtk: MTKView?
    private var queue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private var particles: MTLBuffer?

    // animation state (same meaning as in ring.html)
    private var now: Float = 0
    private var last = CACurrentMediaTime()
    private var pulseAt: Float = -1e9
    private var energy: Float = 0
    private var spinBoost: Float = 0          // extra turn from pulses (integral of energy)
    private var col = RingView.gray
    private var colTarget = RingView.gray

    // pill
    private let overlay = NSView()
    private let message = CALayer()
    private let pill = CALayer()
    private let mainText = CATextLayer()
    private let subText = CATextLayer()
    private var lastPos: Float = -1

    // status
    private var shown: CombinedStatus?
    private var lastSwap = Date.distantPast
    private var pending: CombinedStatus?
    private var throttle: Timer?
    private var swapToken = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        setUpMetal()
        setUpPill()
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Metal

    private struct Particle { var a0, r, w, ph, b, s, tf, k: Float }
    private struct Uniforms {
        var now, spin, energy, ring, cx, cy, w, h, scale, cr, cg, cb, dot, form: Float
    }
    /// Center dot radius, as a share of the ring radius.
    private static let dotSize: Float = 0.30

    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct Particle { float a0, r, w, ph, b, s, tf, k; };
    struct Uniforms { float now, spin, energy, ring, cx, cy, w, h, scale, cr, cg, cb, dot, form; };
    struct Out { float4 pos [[position]]; float size [[point_size]]; float alpha; };

    vertex Out ringVertex(uint id [[vertex_id]], const device Particle* P [[buffer(0)]],
                          constant Uniforms& u [[buffer(1)]]) {
        Particle p = P[id];
        float t = u.now, e = u.energy;
        Out o;
        if (id >= RING_N) {
            // center dot: no spin; each particle twinkles and wanders a little around its own spot
            float tw = 0.5 + 0.5 * sin(t * p.tf + p.ph * 5);
            tw *= tw; tw *= tw;
            // the whole dot breathes slowly (40% to 100% and back, every 4.5 s, like the pill),
            // so no pixel stays lit at one brightness
            float breath = 0.4 + 0.6 * (0.5 - 0.5 * cos(t * 1.3963));
            float alpha = min(1.0, p.b * (0.35 + tw * 0.65)) * u.dot * breath * (p.k > 0.5 ? 0.4 : 1.0);   // fill is fainter
            float ang = p.a0, rr = u.ring * DOT_SIZE * p.r;
            if (fract(p.ph * 7.31) < 0.5) {
                // a flyer: leaves the big ring at its own moment and spirals in, landing a little ahead
                float lp = saturate((u.form - fract(p.ph * 13.7 + p.tf * 3.1) * 0.6) / 0.4);
                float e = lp * lp * (3 - 2 * lp);
                ang = p.a0 - 1.2 * (1 - e);
                rr = mix(u.ring * (0.97 + 0.06 * fract(p.ph * 3.3)), rr, e);
                float flying = min(1.0, p.b * (0.45 + tw * 0.55)) * u.dot;   // as bright as a ring particle
                alpha = min(1.0, lp / 0.08) * mix(flying, alpha, e);
            } else {
                alpha *= smoothstep(0.3, 1.0, u.form);                          // a fader
            }
            float x = u.cx + cos(ang) * rr + sin(t * 0.3 * p.tf + p.ph) * 2.0;
            float y = u.cy + sin(ang) * rr + cos(t * 0.27 * p.tf + p.ph * 1.3) * 2.0;
            o.alpha = alpha;
            o.size = p.s * u.scale;
            o.pos = float4((x + p.s * 0.5) / u.w * 2 - 1, 1 - (y + p.s * 0.5) / u.h * 2, 0, 1);
            return o;
        }
        float a = p.a0 + p.w * (t + u.spin);
        float breathe = 1 + sin(t * 0.5 + p.ph) * 0.012 + e * 0.03 * sin(p.ph * 3);
        float r = u.ring * p.r * breathe;
        float x = u.cx + cos(a) * r, y = u.cy + sin(a) * r;          // points, y down
        // each particle twinkles on its own slow cycle; only the brief peaks get bright
        float tw = 0.5 + 0.5 * sin(t * p.tf + p.ph * 5);
        tw *= tw; tw = tw * tw * tw; tw *= tw;
        // soft wave travelling round the ring; only some particles catch it
        float m = fmod(fmod(a - t * 0.6, 6.2832) + 6.2832, 6.2832);
        float d = 3.1416 - abs(m - 3.1416);
        float wave = exp(-(d * d) / 0.6) * p.k * 1.3;
        o.alpha = min(1.0, p.b * (0.2 + tw * 0.8 + wave + e * 0.3));
        o.size = p.s * u.scale;
        o.pos = float4((x + p.s * 0.5) / u.w * 2 - 1, 1 - (y + p.s * 0.5) / u.h * 2, 0, 1);
        return o;
    }
    fragment float4 ringFragment(Out in [[stage_in]], constant Uniforms& u [[buffer(1)]]) {
        return float4(float3(u.cr, u.cg, u.cb) * in.alpha, 1);   // added on top, like light
    }
    """

    private func setUpMetal() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let lib = try? device.makeLibrary(source: Self.shader
                .replacingOccurrences(of: "RING_N", with: "\(N)u")
                .replacingOccurrences(of: "DOT_SIZE", with: "\(Self.dotSize)"), options: nil) else { return }
        let v = MTKView(frame: bounds, device: device)
        v.autoresizingMask = [.width, .height]
        v.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        v.colorPixelFormat = .bgra8Unorm
        v.preferredFramesPerSecond = Self.fps
        v.delegate = self
        addSubview(v)
        mtk = v

        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = lib.makeFunction(name: "ringVertex")
        desc.fragmentFunction = lib.makeFunction(name: "ringFragment")
        let ca = desc.colorAttachments[0]!
        ca.pixelFormat = v.colorPixelFormat
        ca.isBlendingEnabled = true                       // additive, like canvas 'lighter'
        ca.rgbBlendOperation = .add
        ca.sourceRGBBlendFactor = .one
        ca.destinationRGBBlendFactor = .one
        pipeline = try? device.makeRenderPipelineState(descriptor: desc)
        queue = device.makeCommandQueue()

        func rnd() -> Float { Float.random(in: 0..<1) }
        func gauss() -> Float { (rnd() + rnd() + rnd() - 1.5) / 1.5 }
        var ps = (0..<N).map { _ in
            Particle(a0: rnd() * 2 * .pi, r: 1 + gauss() * 0.07, w: 0.04 + rnd() * 0.05, ph: rnd() * 6.28,
                     b: 0.3 + rnd() * 0.7, s: rnd() < 0.1 ? 1.6 : 1, tf: 0.3 + rnd() * 0.9, k: pow(rnd(), 1.3))
        }
        // the dot: a thin, bright edge (k = 0) around a sparse, faint fill (k = 1)
        ps += (0..<M).map { i in
            let fill = i % 10 < 3
            return Particle(a0: rnd() * 2 * .pi, r: fill ? sqrt(rnd()) * 0.85 : 1 + gauss() * 0.05, w: 0, ph: rnd() * 6.28,
                            b: 0.35 + rnd() * 0.65, s: rnd() < 0.1 ? 1.6 : 1, tf: 0.3 + rnd() * 0.9, k: fill ? 1 : 0)
        }
        particles = device.makeBuffer(bytes: &ps, length: MemoryLayout<Particle>.stride * (N + M))
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        let t = CACurrentMediaTime()
        let dt = Float(min(0.1, t - last)); last = t; now += dt
        for k in 0..<3 { col[k] += (colTarget[k] - col[k]) * min(1, dt * 1.2) }
        dot += (dotTarget - dot) * min(1, dt * 1.2)      // only ever eases out; showing is the forming
        if abs(dotTarget - dot) < 0.002 { dot = dotTarget }
        let form = min(1, max(0, (now - formAt) / Self.formTime))
        // pulse envelope: eases in over 1.5 s, then fades out slowly; no instant jumps
        let pt = now - pulseAt, up: Float = 1.5
        energy = pt < 0 ? 0 : pt < up ? (pt / up) * (pt / up) * (3 - 2 * pt / up) : exp(-(pt - up) * 0.5)
        spinBoost += energy * 1.5 * dt

        let W = Float(bounds.width), H = Float(bounds.height)
        // a tiny, slow drift around the exact center (burn-in), as in ring.html
        let cx = W / 2 + sin(now * 0.013) * W * 0.01, cy = H / 2 + sin(now * 0.017) * H * 0.01
        if now - lastPos > 0.5 || lastPos < 0 {
            lastPos = now
            CATransaction.begin(); CATransaction.setDisableActions(true)
            message.position = CGPoint(x: CGFloat(cx), y: CGFloat(H - cy))   // layer y is up
            CATransaction.commit()
        }

        guard let pipeline, let queue, let particles, let pass = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable, let cmd = queue.makeCommandBuffer(),
              let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
        var u = Uniforms(now: now, spin: spinBoost, energy: energy, ring: min(W, H) * 0.36, cx: cx, cy: cy,
                         w: W, h: H, scale: Float(window?.backingScaleFactor ?? 2),
                         cr: col.x, cg: col.y, cb: col.z, dot: dot, form: form)
        enc.setRenderPipelineState(pipeline)
        enc.setVertexBuffer(particles, offset: 0, index: 0)
        enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
        enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
        enc.drawPrimitives(type: .point, vertexStart: 0, vertexCount: dot > 0 ? N + M : N)
        enc.endEncoding()
        cmd.present(drawable)
        cmd.commit()
    }

    // MARK: pill

    private func setUpPill() {
        overlay.frame = bounds
        overlay.autoresizingMask = [.width, .height]
        overlay.layer = CALayer()
        overlay.wantsLayer = true
        addSubview(overlay)
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        message.opacity = 0
        overlay.layer!.addSublayer(message)
        pill.borderWidth = 1
        message.addSublayer(pill)
        for t in [mainText, subText] { t.contentsScale = scale; pill.addSublayer(t) }
        // the pill throbs slowly (0.25 to 0.70 and back over 4.5 s), so its pixels are never lit steadily
        let throb = CABasicAnimation(keyPath: "opacity")
        throb.fromValue = 0.25; throb.toValue = 0.70
        throb.duration = 2.245; throb.autoreverses = true; throb.repeatCount = .infinity
        throb.timingFunction = CAMediaTimingFunction(controlPoints: 0.37, 0, 0.63, 1)   // sine-like
        throb.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 24, preferred: 24)
        pill.add(throb, forKey: "throb")
    }

    private func layoutPill(main: String, sub: String, amber: Bool) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let c = amber ? Self.amberText : Self.grayText
        let mf = NSFont.systemFont(ofSize: 15), sf = NSFont.systemFont(ofSize: 12)
        let mAttr: [NSAttributedString.Key: Any] = [.font: mf, .kern: 0.15, .foregroundColor: c]
        let sAttr: [NSAttributedString.Key: Any] = [.font: sf, .foregroundColor: c.withAlphaComponent(0.55)]
        let ms = (main as NSString).size(withAttributes: mAttr)
        let ss = sub.isEmpty ? .zero : (sub as NSString).size(withAttributes: sAttr)
        let gap: CGFloat = sub.isEmpty ? 0 : 10
        let w = ceil(ms.width + gap + ss.width) + 40, h: CGFloat = 38
        pill.bounds = CGRect(x: 0, y: 0, width: w, height: h)
        pill.position = .zero
        pill.cornerRadius = h / 2
        pill.borderColor = c.withAlphaComponent(0.28).cgColor
        pill.backgroundColor = c.withAlphaComponent(0.05).cgColor
        mainText.string = NSAttributedString(string: main, attributes: mAttr)
        subText.string = NSAttributedString(string: sub, attributes: sAttr)
        // both texts share one baseline, with the 15 pt text centered in the pill
        let baseline = h / 2 - (mf.ascender + mf.descender) / 2
        mainText.frame = CGRect(x: 20, y: baseline + mf.descender, width: ceil(ms.width) + 2, height: ceil(mf.ascender - mf.descender) + 1)
        subText.frame = CGRect(x: 20 + ceil(ms.width) + gap, y: baseline + sf.descender, width: ceil(ss.width) + 2, height: ceil(sf.ascender - sf.descender) + 1)
        CATransaction.commit()
    }

    private func fadeMessage(to v: Float, duration: Double) {
        CATransaction.begin(); CATransaction.setAnimationDuration(duration)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
        message.opacity = v
        CATransaction.commit()
    }

    // MARK: status

    /// Show a status. The text fades out, changes and fades back in; detail-only changes
    /// (which tool is running) update at most every 6 seconds, so it never flickers.
    func apply(_ s: CombinedStatus) {
        if let cur = shown, cur == s { return }
        let quiet = !s.hasNews
        let stateChanged = shown == nil || s.state != shown!.state || s.amber != shown!.amber
            || s.title != shown!.title || quiet != !shown!.hasNews
        if !stateChanged && Date().timeIntervalSince(lastSwap) < 6 {
            pending = s
            throttle?.invalidate()
            throttle = Timer.scheduledTimer(withTimeInterval: 6, repeats: false) { [weak self] _ in
                guard let self, let p = self.pending else { return }
                self.pending = nil; self.apply(p)
            }
            return
        }
        let first = shown == nil
        shown = s; lastSwap = Date()
        colTarget = (s.amber && !quiet) ? Self.amber : Self.gray
        // An unseen Done: "Done" shows in the pill for a few seconds, the pill fades out, then
        // the inner ring fades in and stays. Every other state is unchanged.
        let showDot = !quiet && s.amber && s.state == .done
        let wasDot = dotTarget > 0 || dotComing
        if !showDot { dotTarget = 0 }
        dotComing = showDot
        if !first && stateChanged { pulseAt = now }       // gentle pulse through the ring
        if showDot && wasDot { return }                   // already showing the inner ring

        swapToken += 1
        let token = swapToken
        let wasVisible = message.opacity > 0
        fadeMessage(to: 0, duration: wasVisible ? 1.6 : 0)
        if quiet { return }                               // nothing going on: just the particles
        DispatchQueue.main.asyncAfter(deadline: .now() + (wasVisible ? 1.6 : 0)) { [weak self] in
            guard let self, token == self.swapToken else { return }
            self.layoutPill(main: s.title, sub: s.detail, amber: s.amber)
            self.fadeMessage(to: 1, duration: 1.6)
            guard showDot else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6 + 4) { [weak self] in
                guard let self, token == self.swapToken else { return }
                self.fadeMessage(to: 0, duration: 1.6)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
                    guard let self, token == self.swapToken else { return }
                    if self.dotTarget == 0 { self.formAt = self.now }
                    self.dotTarget = 1; self.dot = 1; self.dotComing = false
                }
            }
        }
    }
}
