import SwiftUI

/// A single layer around the dial. The pointer is in the unscaled dial's
/// coordinate space. The extra drawing room lets sparks travel past its rim.
struct DialStars: View {
    let reveal: CGFloat
    let hover: CGPoint?
    let burst: Int
    let scanning: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var ignition: Date?
    @State private var epoch = Date.now
    @State private var lastPointer: CGPoint?

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            let idle = hover == nil && !scanning && ignition == nil
            TimelineView(.animation(minimumInterval: 1 / 60, paused: reduceMotion || idle)) { tick in
                StarHalo(
                    side: side,
                    reveal: reduceMotion ? 1 : reveal,
                    intensity: hover == nil ? 0 : 1,
                    pointer: hover ?? lastPointer,
                    time: reduceMotion ? 0 : max(0, tick.date.timeIntervalSince(epoch)),
                    pulse: reduceMotion ? nil : ignition.map { max(0, tick.date.timeIntervalSince($0)) },
                    scanning: scanning
                )
                .animation(reduceMotion ? nil : .easeOut(duration: 0.26), value: hover != nil)
                .padding(-side * 0.2)
            }
        }
        .onChange(of: hover) { old, new in
            if new == nil { lastPointer = old }
        }
        .task(id: burst) {
            guard burst > 0, !reduceMotion else { return }
            ignition = .now
            do { try await Task.sleep(for: .milliseconds(1150)) } catch { return }
            ignition = nil
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct StarHalo: View, Animatable {
    let side: CGFloat
    var reveal: CGFloat
    var intensity: CGFloat
    let pointer: CGPoint?
    let time: Double
    let pulse: Double?
    let scanning: Bool

    nonisolated var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(reveal, intensity) }
        set { reveal = newValue.first; intensity = newValue.second }
    }

    var body: some View {
        Canvas { context, size in
            guard side > 0 else { return }
            context.translateBy(x: size.width / 2, y: size.height / 2)
            // Work in points at the design diameter. The geometry and brush
            // widths then scale together on compact windows and large displays.
            context.scaleBy(x: side / 360, y: side / 360)
            let progress = min(1, max(0, Double(reveal)))
            let radius = 158.4 * DialGeometry.scale(progress)
            let pointerX = Double((pointer?.x ?? side / 2) / side - 0.5)
            let pointerY = Double((pointer?.y ?? side / 2) / side - 0.5)
            let bearing = atan2(pointerY, pointerX)
            let focus = min(1, hypot(pointerX, pointerY) * 5) * Double(intensity)
            let growing = sin(.pi * progress)
            let light = max(Double(intensity), growing, scanning ? 0.65 : 0)

            // Fixed angular spacing plus an irrational stride for scatter avoids
            // randomizing the brush strokes when SwiftUI refreshes the view.
            for i in 0..<54 {
                let seed = Double(i) * 2.39996323
                let angle = seed + 0.12 * time + 0.7 * progress
                let proximity = pow(max(0, cos(angle - bearing)), 8) * focus
                let pull = sin(bearing - angle) * proximity * 0.58
                let orbit = radius + 16 + 8 * sin(seed * 5 + time * 0.64) + 7 * cos(seed * 11) - 5 * proximity
                let glint = 0.5 + 0.5 * sin(seed * 9 + time * 3.4)
                let alpha = min(1, (0.28 + 0.62 * glint) * light + proximity)
                guard alpha > 0.01 else { continue }
                let point = polar(angle + pull, orbit)
                let color: Color = i.isMultiple(of: 4) ? Color(rgb: 0xBDE9FF) : AtlasColor.gold
                if i.isMultiple(of: 7) {
                    star(&context, at: point, size: 3.5 + 3 * glint + 3 * proximity, color: color, alpha: alpha)
                } else {
                    let length = 1.5 + glint * 2 + proximity * 5
                    fleck(&context, at: point, angle: angle + pull, length: length, color: color, alpha: alpha)
                }
            }
            if focus > 0.01 {
                star(&context, at: polar(bearing, radius), size: 11, color: AtlasColor.gold, alpha: focus)
            }
            if scanning { comet(&context, radius: radius) }
            if let pulse { flare(&context, radius: radius, elapsed: pulse) }
        }
    }

    private func polar(_ angle: Double, _ radius: Double) -> CGPoint {
        CGPoint(x: cos(angle) * radius, y: sin(angle) * radius)
    }

    private func fleck(_ context: inout GraphicsContext, at p: CGPoint, angle: Double,
                       length: Double, color: Color, alpha: Double) {
        let end = CGPoint(x: p.x - sin(angle) * length, y: p.y + cos(angle) * length)
        var path = Path()
        path.move(to: p)
        path.addLine(to: end)
        context.stroke(path, with: .color(color.opacity(alpha)), style: StrokeStyle(lineWidth: 1.7, lineCap: .round))
    }

    private func star(_ context: inout GraphicsContext, at p: CGPoint, size: Double, color: Color, alpha: Double) {
        let glow = size * 2.4
        let halo = CGRect(x: p.x - glow, y: p.y - glow, width: 2 * glow, height: 2 * glow)
        context.fill(Path(ellipseIn: halo), with: .radialGradient(
            Gradient(colors: [color.opacity(alpha * 0.87), color.opacity(0)]),
            center: p, startRadius: 0, endRadius: glow
        ))
        var path = Path()
        path.move(to: CGPoint(x: p.x, y: p.y - size))
        for tip in [CGPoint(x: p.x + size * 0.74, y: p.y), CGPoint(x: p.x, y: p.y + size),
                    CGPoint(x: p.x - size * 0.74, y: p.y), CGPoint(x: p.x, y: p.y - size)] {
            path.addQuadCurve(to: tip, control: p)
        }
        context.fill(path, with: .color(.white.opacity(alpha)))
    }

    private func comet(_ context: inout GraphicsContext, radius: Double) {
        let head = time * 2.1 - .pi / 2
        for index in 0..<24 {
            let trail = Double(index) / 24
            let angle = head - trail * 1.25
            let r = radius + 9 + trail * 6
            fleck(&context, at: polar(angle, r), angle: angle, length: r * 0.046,
                  color: AtlasColor.ivory, alpha: (1 - trail) * (1 - trail))
        }
        star(&context, at: polar(head, radius + 9), size: 9, color: AtlasColor.gold, alpha: 1)
    }

    private func flare(_ context: inout GraphicsContext, radius: Double, elapsed: Double) {
        for index in 0..<42 {
            let seed = Double(index) * 2.39996323
            let delay = 0.08 * (1 + cos(seed * 7))
            let t = (elapsed - delay) / (0.81 + 0.13 * sin(seed * 3))
            guard t > 0 && t < 1 else { continue }
            let travel = 1 - pow(1 - t, 3)
            let angle = seed - 0.48 * travel
            let r = radius + travel * (48 + 26 * sin(seed * 4))
            let alpha = min(1, t * 12) * (1 - t * t)
            let color: Color = index.isMultiple(of: 3) ? Color(rgb: 0x96E0FF) : AtlasColor.gold
            if index.isMultiple(of: 5) {
                star(&context, at: polar(angle, r), size: 10 - 6 * t, color: color, alpha: alpha)
            } else {
                fleck(&context, at: polar(angle, r), angle: angle + 0.77, length: 10 - 8 * t, color: color, alpha: alpha)
            }
        }
    }
}
