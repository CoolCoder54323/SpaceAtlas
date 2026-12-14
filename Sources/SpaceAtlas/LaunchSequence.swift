import SwiftUI

/// The sky and spiral underneath are the real welcome view. Only the Earth
/// plate, typography and flight pass disappear at the end of this shot.
struct LaunchSequence: View {
    // The softened sparkle peaks about 350 ms in, during the second line.
    // The sweep has a quiet lead-in, so start it at ignition.
    static let openingTime = 0.28
    static let liftoffTime = 3.94
    static let duration = 6.9

    let feedback: (AtlasCue) -> Void
    let finish: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date.now
    @State private var finished = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: reduceMotion || finished)) { tick in
            LaunchFrame(elapsed: tick.date.timeIntervalSince(start), still: reduceMotion)
        }
        .contentShape(Rectangle())
        .overlay(alignment: .bottomTrailing) {
            Button(action: complete) {
                Label(reduceMotion ? "Continue" : "Skip intro", systemImage: "chevron.right")
            }
            .buttonStyle(AtlasButtonStyle())
            .background(AtlasColor.canvas.opacity(0.52), in: RoundedRectangle(cornerRadius: 9))
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("skipLaunch")
            .padding(30)
        }
        .task(id: reduceMotion) {
            guard !reduceMotion else { return }
            start = .now
            do {
                for (time, cue) in [(Self.openingTime, AtlasCue.opening), (Self.liftoffTime, .liftoff)] {
                    // Use the animation clock, not accumulated sleeps. Never play a
                    // backlog of sounds if the app was suspended during the shot.
                    try await Task.sleep(for: .seconds(max(0, time - Date.now.timeIntervalSince(start))))
                    guard !finished else { return }
                    if Date.now.timeIntervalSince(start) < time + 0.2 { feedback(cue) }
                }
                try await Task.sleep(for: .seconds(max(0, Self.duration - Date.now.timeIntervalSince(start))))
                complete()
            } catch { return }
        }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced { AtlasFeedback.shared.silence() }
        }
        .onDisappear { AtlasFeedback.shared.silence() }
    }

    private func complete() {
        guard !finished else { return }
        finished = true
        finish()
    }
}

struct LaunchFrame: View {
    let elapsed: TimeInterval
    var still = false

    var body: some View {
        GeometryReader { proxy in
            let shot = LaunchShot(time: still ? 1.8 : max(0, elapsed), size: proxy.size)
            ZStack(alignment: .topLeading) {
                if shot.earthOpacity > 0 {
                    AtlasBackdrop(scene: .launch, emphasis: 1)
                        .frame(width: 1536 * shot.scale, height: 1024 * shot.scale)
                        .mask {
                            LinearGradient(colors: [.white.opacity(1 - shot.ease(4.02, 4.34)), .white],
                                           startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.28))
                        }
                        .offset(x: shot.pad.x - 1182 * shot.scale, y: shot.pad.y - 828 * shot.scale)
                        .opacity(shot.earthOpacity)
                }
                Canvas { context, _ in shot.render(in: &context) }
                caption(shot)
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .clipped()
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Where did all the space go? Let’s find it.")
    }

    private func caption(_ shot: LaunchShot) -> some View {
        let font = min(122, shot.size.width * 0.079, shot.size.height * 0.117)
        let question = still ? 1 : 1 - shot.ease(2.28, 2.86)
        let answer = still ? 1 : shot.ease(2.64, 3.32) * (1 - shot.ease(4.11, 4.69))
        return ZStack(alignment: .leading) {
            VStack(alignment: .leading, spacing: -font * 0.12) {
                Text("Where did all")
                    .opacity(shot.ease(0.18, 0.86))
                    .offset(y: (1 - shot.ease(0.18, 0.96)) * 20)
                Text("the space go?").italic().foregroundStyle(AtlasColor.sunlight)
                    .opacity(shot.ease(0.54, 1.22))
                    .offset(y: (1 - shot.ease(0.54, 1.32)) * 24)
            }
            .opacity(question)
            .offset(y: -20 * (1 - question))
            HStack(spacing: font * 0.28) {
                Text("Let’s")
                Text("find it.").italic().foregroundStyle(AtlasColor.sunlight)
            }
            .opacity(answer)
            .offset(y: still ? font * 1.55 : 18 * (1 - answer))
        }
        .font(.system(size: font, design: .serif))
        .tracking(-0.045 * font)
        .foregroundStyle(AtlasColor.ivory)
        .fixedSize()
        .shadow(color: .black.opacity(0.4), radius: 6, y: 2)
        .frame(width: shot.size.width, height: shot.size.height * 0.76, alignment: .leading)
        .padding(.leading, shot.size.width * 0.095)
    }
}

/// Design points are in the painting’s 1536 × 1024 space. Anchor the camera
/// at the gantry, so the engines touch the ridge at every window aspect ratio.
private struct LaunchShot {
    let time: Double
    let size: CGSize
    var scale: Double { max(size.width / 1536, size.height / 1024) }
    var ignition: Double { ease(3.94, 4.24) }
    var panFraction: Double { pow(ease(4.34, 6.12), 2) }
    var pan: Double { size.height * 0.84 * panFraction }
    var earthOpacity: Double { 1 - ease(4.98, 5.96) }
    var pad: CGPoint { CGPoint(x: size.width * 1182 / 1536, y: size.height * 828 / 1024 + pan) }

    func ease(_ start: Double, _ end: Double) -> Double {
        let t = min(1, max(0, (time - start) / (end - start)))
        return t * t * (3 - 2 * t)
    }

    // The two curves share a tangent. Bank across the lip of the spiral,
    // following its curl into the exact point from which the storage dial grows.
    private func position(at seconds: Double) -> CGPoint {
        let start = CGPoint(x: pad.x, y: size.height * 828 / 1024 - scale * 100)
        let bend = CGPoint(x: size.width * 0.698, y: size.height * 0.30)
        let target = WelcomeLayout(size: size).center
        if seconds <= 4.24 { return start }
        if seconds >= 6.55 { return target }
        let path: (CGPoint, CGPoint, CGPoint, CGPoint)
        let t: Double
        if seconds < 5.68 {
            t = (seconds - 4.24) / 1.44
            path = (start, start, CGPoint(x: pad.x, y: size.height * 0.36), bend)
        } else {
            t = (seconds - 5.68) / 0.87
            path = (bend, CGPoint(x: size.width * 0.655, y: size.height * 0.264),
                    CGPoint(x: size.width * 0.595, y: size.height * 0.506), target)
        }
        let (a, b, c, d) = path
        func cubic(_ a: Double, _ b: Double, _ c: Double, _ d: Double) -> Double {
            let u = 1 - t
            return u * u * u * a + 3 * u * t * (u * b + t * c) + t * t * t * d
        }
        return CGPoint(x: cubic(a.x, b.x, c.x, d.x), y: cubic(a.y, b.y, c.y, d.y))
    }

    func render(in context: inout GraphicsContext) {
        if earthOpacity > 0 {
            var ground = context
            ground.opacity = earthOpacity
            ground.translateBy(x: pad.x, y: pad.y)
            ground.scaleBy(x: scale, y: scale)
            for (i, star) in [(-1090, -635), (-992, -688), (-242, -472), (-177, -542),
                              (120, -548), (71, -114), (22, -18)].enumerated() {
                let strength = 0.5 + 0.5 * sin(time * 3 + Double(i) * 2.4)
                glint(&ground, at: CGPoint(x: star.0, y: star.1), radius: 3 + strength * 7, intensity: strength)
            }
            ground.fill(Path(ellipseIn: CGRect(x: -50, y: -4, width: 100, height: 9)),
                        with: .color(AtlasColor.canvas.opacity(0.8)))
            if ignition > 0 { plume(&ground) }
        }
        if time > 5 { wake(&context) }
        if time < 6.55 {
            let center = position(at: time)
            let ahead = position(at: time + 0.003)
            let angle = time > 4.24 ? atan2(ahead.x - center.x, center.y - ahead.y) : 0
            let depth = scale * (1 - 0.65 * ease(4.75, 5.9) - 0.35 * ease(5.9, 6.55))
            var craft = context
            craft.translateBy(x: center.x, y: center.y)
            craft.rotate(by: .radians(angle))
            craft.scaleBy(x: depth, y: depth)
            craft.translateBy(x: 0, y: 100)
            if ignition > 0 { exhaust(&craft) }
            rocket(&craft)
        }
        let flash = ease(6.35, 6.55) * (1 - ease(6.55, 6.89))
        if flash > 0 {
            glint(&context, at: WelcomeLayout(size: size).center, radius: scale * 82 * flash, intensity: flash)
        }
    }

    private func glint(_ context: inout GraphicsContext, at point: CGPoint, radius: Double, intensity: Double) {
        var glow = context
        glow.translateBy(x: point.x, y: point.y)
        glow.opacity *= intensity
        glow.blendMode = .plusLighter
        haze(&glow, at: .zero, radius: 2.6 * radius, color: AtlasColor.amber.opacity(0.75))
        var star = Path()
        star.move(to: CGPoint(x: 0, y: -radius))
        for p in [CGPoint(x: radius * 0.78, y: 0), CGPoint(x: 0, y: radius),
                  CGPoint(x: -radius * 0.78, y: 0), CGPoint(x: 0, y: -radius)] {
            star.addQuadCurve(to: p, control: .zero)
        }
        glow.fill(star, with: .color(AtlasColor.ivory))
    }

    private func haze(_ context: inout GraphicsContext, at point: CGPoint, radius: Double, color: Color) {
        let bounds = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
        context.fill(Path(ellipseIn: bounds), with: .radialGradient(Gradient(colors: [color, color.opacity(0)]),
                                                          center: point, startRadius: 0, endRadius: radius))
    }
}

private extension LaunchShot {
    // Smoke rolls away from the pad, then rises as it cools. A fixed seed
    // gives each puff its own volume, emission time and lateral velocity.
    func plume(_ context: inout GraphicsContext) {
        let age = time - 3.94
        let cool = Color(rgb: 0x7D90B6)
        let hot = Color(rgb: 0xFFAF70)
        for i in 0..<76 {
            let seed = Double(i) * 2.39996323
            let life = age - Double(i) * 0.01
            guard life > 0 else { continue }
            let speed = 0.67 + 0.31 * sin(seed * 5)
            let drift = (1 - exp(-life * 2.5)) * 300 * speed
            let x = (i.isMultiple(of: 2) ? -1 : 1) * drift
            let y = 9 + drift * 0.045 - life * (28 + 42 * cos(seed * 7)) - life * life * 24
            let radius = min(1, life * 4) * (49 + 20 * sin(seed * 3) + 46 * life)
            let heat = max(0, 1 - drift / 250 - life * 0.52)
            let shadow = Color(rgb: 0x445887)
            // The upper face catches the flame. Stagger the lit surface so the
            // billows read as one turbulent cloud rather than individual beads.
            let warmth = 0.68 + 0.32 * sin(seed * 4)
            let crest = CGPoint(x: x * 0.94, y: y - radius * (0.22 + 0.19 * sin(seed)))
            haze(&context, at: CGPoint(x: x, y: y), radius: radius, color: shadow.opacity(0.42))
            haze(&context, at: crest, radius: radius * 0.92, color: cool.opacity(0.54))
            haze(&context, at: crest, radius: radius * 0.73, color: hot.opacity(heat * warmth))
        }
        let light = ignition * (1 - ease(4.34, 4.9))
        haze(&context, at: .zero, radius: 148, color: hot.opacity(light))
        glint(&context, at: .zero, radius: 48, intensity: light)
        for i in 0..<56 {
            let t = age - Double(i) * 0.008
            guard t > 0, t < 0.9 else { continue }
            let seed = Double(i) * 2.39996323
            let x = t * (230 + 140 * cos(seed)) * (i.isMultiple(of: 2) ? -1 : 1)
            let y = t * (245 * t - 190 - 80 * sin(seed * 3))
            context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 3, height: 2)),
                         with: .color(AtlasColor.gold.opacity(1 - t / 0.9)))
        }
    }

    func exhaust(_ context: inout GraphicsContext) {
        var fire = context
        fire.blendMode = .plusLighter
        fire.opacity = ignition
        let flicker = 1 + sin(time * 61) * 0.09 + cos(time * 47) * 0.06
        let length = (20 + 174 * ease(4.18, 4.99)) * flicker
        haze(&fire, at: CGPoint(x: 0, y: 12), radius: 75 * flicker, color: AtlasColor.amber)
        for (w, h, color) in [(23.0, length, AtlasColor.amber),
                              (14.0, length * 0.88, AtlasColor.gold), (9.0, length * 0.54, Color.white)] {
            var jet = Path()
            jet.move(to: CGPoint(x: -10, y: -2))
            jet.addQuadCurve(to: CGPoint(x: 0, y: h), control: CGPoint(x: -w, y: h * 0.45))
            jet.addQuadCurve(to: CGPoint(x: 10, y: -2), control: CGPoint(x: w, y: h * 0.45))
            fire.fill(jet, with: .linearGradient(Gradient(colors: [color, color, color.opacity(0)]),
                                                 startPoint: .zero, endPoint: CGPoint(x: 0, y: h)))
        }
    }

    func wake(_ context: inout GraphicsContext) {
        var trail = context
        trail.blendMode = .plusLighter
        trail.opacity = ease(5, 5.55) * (1 - ease(6.5, 6.86))
        for i in 0..<120 {
            let seed = Double(i) * 2.39996323
            let age = Double(i) / 120
            let emitted = time - age * 0.91
            guard emitted <= 6.55 else { continue }
            let p = position(at: emitted)
            let scatter = age * (32 + 24 * cos(seed * 6)) * scale
            let dot = CGPoint(x: p.x + sin(seed) * scatter, y: p.y + cos(seed) * scatter + age * 17)
            let radius = scale * (2.5 + 1.5 * sin(seed * 11))
            let tint = i.isMultiple(of: 5) ? Color(rgb: 0xA9DDFF) : AtlasColor.gold
            trail.fill(Path(ellipseIn: CGRect(x: dot.x, y: dot.y, width: radius, height: radius)),
                       with: .color(tint.opacity(1 - age)))
            if i.isMultiple(of: 3) {
                haze(&trail, at: p, radius: 18 * scale, color: tint.opacity(0.28 * (1 - age)))
            }
        }
    }

    /// Metallic surfaces use the same directional light as the dawn on the
    /// right. Local origin is the engine bell and the nose points up.
    func rocket(_ context: inout GraphicsContext) {
        let navy = AtlasColor.canvas
        let brass = AtlasColor.gold
        let ivory = Color(rgb: 0xFFFAE9)
        let vermilion = [Color(rgb: 0x532339), Color(rgb: 0xAD3529), Color(rgb: 0xF46B3F), brass]
        let enamel = [Color(rgb: 0x253961), Color(rgb: 0x839EC3), ivory, Color(rgb: 0xFFE1A0)]
        func metal(_ colors: [Color], width: Double = 21) -> GraphicsContext.Shading {
            .linearGradient(Gradient(colors: colors), startPoint: CGPoint(x: -width, y: 0),
                            endPoint: CGPoint(x: width, y: 0))
        }
        let engine = Path(roundedRect: CGRect(x: -13, y: -25, width: 26, height: 24), cornerRadius: 2)
        context.fill(engine, with: metal([navy, AtlasColor.panel, AtlasColor.secondary, navy], width: 13))
        for side in [-1.0, 1.0] {
            var fin = Path()
            fin.move(to: CGPoint(x: side * 18, y: -82))
            fin.addQuadCurve(to: CGPoint(x: side * 39, y: 0), control: CGPoint(x: side * 42, y: -59))
            fin.addQuadCurve(to: CGPoint(x: side * 12, y: -21), control: CGPoint(x: side * 31, y: -20))
            fin.closeSubpath()
            context.fill(fin, with: metal(vermilion, width: 46))
            context.stroke(fin, with: .color(navy), lineWidth: 1.4)
        }
        var hull = Path()
        hull.move(to: CGPoint(x: 0, y: -210))
        for side in [1.0, -1.0] {
            let shoulder = CGPoint(x: side * 21, y: -142)
            let top = CGPoint(x: side * 19, y: -178)
            let tail = CGPoint(x: side * 15, y: -16)
            let bottom = CGPoint(x: side * 24, y: -75)
            if side == 1 {
                hull.addQuadCurve(to: shoulder, control: top)
                hull.addQuadCurve(to: tail, control: bottom)
            } else {
                hull.addLine(to: tail)
                hull.addQuadCurve(to: shoulder, control: bottom)
                hull.addQuadCurve(to: CGPoint(x: 0, y: -210), control: top)
            }
        }
        context.fill(hull, with: metal(enamel))
        var trim = context
        trim.clip(to: hull)
        for (y, height) in [(-210, 52), (-153, 3), (-53, 7), (-24, 8)] {
            trim.fill(Path(CGRect(x: -24, y: y, width: 48, height: height)), with: metal(vermilion))
        }
        for y in [-91.0, -87, -44, -40, -36] {
            trim.fill(Path(CGRect(x: -24, y: y, width: 48, height: 1.5)), with: .color(navy.opacity(0.48)))
        }
        context.stroke(hull, with: .color(navy), lineWidth: 1.7)
        for (radius, color) in [(14.0, navy), (12.0, brass), (10.0, AtlasColor.rail)] {
            let window = CGRect(x: -radius, y: -121 - radius, width: 2 * radius, height: 2 * radius)
            context.fill(Path(ellipseIn: window), with: .color(color))
        }
        glint(&context, at: CGPoint(x: 4, y: -125), radius: 5, intensity: 0.94)
        glint(&context, at: CGPoint(x: 0, y: -207), radius: 7, intensity: 0.4 + 0.3 * sin(4 * time))
    }
}
