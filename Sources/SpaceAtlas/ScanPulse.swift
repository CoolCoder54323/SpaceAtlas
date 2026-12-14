import AppKit
import AtlasCore
import QuartzCore
import SwiftUI

struct AtlasScanning: View {
    let model: AtlasModel

    var body: some View {
        ZStack {
            AtlasBackdrop(scene: .scanning, emphasis: 0.86)
            LinearGradient(colors: [AtlasColor.canvas.opacity(0.2), AtlasColor.canvas.opacity(0.76)],
                           startPoint: .top, endPoint: .bottom)
            VStack(spacing: 0) {
                AtlasMark()
                    .foregroundStyle(AtlasColor.sunlight)
                    .frame(width: 48, height: 48)
                    .shadow(color: AtlasColor.amber.opacity(0.48), radius: 14)
                    .padding(.bottom, 24)
                Text(model.finishingScan ? "Scan complete" : "Scanning")
                    .font(.system(size: 53, weight: .regular, design: .serif))
                    .tracking(-2)
                    .accessibilityAddTraits(.isHeader)
                Text(model.currentTitle)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(AtlasColor.ivory.opacity(0.75))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.top, 9)
                ScanPulse(complete: model.finishingScan, estimate: model.estimatedScanFraction)
                    .id(model.scanID)
                    .padding(.top, 30)
                ScanReadout(progress: model.progress, remaining: model.estimatedBytesRemaining)
                    .padding(.top, 13)
                Button("Cancel Scan", action: model.cancel)
                    .buttonStyle(AtlasButtonStyle())
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("cancelScan")
                    .padding(.top, 26)
            }
            .foregroundStyle(AtlasColor.ivory)
            .frame(width: 370)
            .padding(.bottom, 18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ScanReadout: View {
    let progress: ScanProgress?
    let remaining: Int64?
    var isLive = false

    var body: some View {
        Group {
            if let remaining {
                let scanned = formatBytes(progress?.bytes ?? 0)
                let left = formatBytes(remaining)
                let rendered = String(localized: "\(scanned) scanned · ≈\(left) left")
                readout(rendered, spoken: String(localized: "\(scanned) scanned, approximately \(left) left"))
            } else if let progress {
                let rendered = String(localized: "\(formatBytes(progress.bytes)) scanned · \(progress.entries.formatted()) items")
                readout(rendered)
            } else {
                Text("Counting files and measuring sizes…")
            }
        }
        .font(.system(size: 13, weight: .medium))
        .monospacedDigit()
        .foregroundStyle(AtlasColor.secondary)
    }
    private func readout(_ text: String, spoken: String? = nil) -> some View {
        LiveScanNumber(text: text, isLive: isLive, size: 13, weight: .medium,
                       color: AtlasColor.secondaryNS, minimumScale: isLive ? 0.8 : 1, spoken: spoken)
    }
}

struct ScanPulse: View {
    let complete: Bool
    let estimate: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var targetFraction: Double? {
        complete ? 1 : estimate.map { max(0.05, min(1, $0)) }
    }

    var body: some View {
        ScanPulseBar(fraction: targetFraction, complete: complete, reduceMotion: reduceMotion)
            .frame(height: 4)
            .accessibilityRepresentation {
                if complete {
                    ProgressView(value: 1.0) { Text("Scan complete") }
                } else if let estimate {
                    ProgressView(value: estimate) { Text("Estimated scan progress") }
                } else {
                    ProgressView { Text("Scanning") }
                }
            }
    }
}

private struct ScanPulseBar: NSViewRepresentable {
    let fraction: Double?
    let complete: Bool
    let reduceMotion: Bool

    func makeNSView(context: Context) -> ScanPulseLayerView { ScanPulseLayerView() }

    func updateNSView(_ view: ScanPulseLayerView, context: Context) {
        view.update(fraction: fraction, complete: complete, reduceMotion: reduceMotion)
    }
}

final class ScanPulseLayerView: NSView {
    private let track = SilentLayer()
    private let viewport = SilentLayer()
    private let band = SilentLayer()
    private let glow = SilentLayer()
    private let fill = SilentGradientLayer()
    private let margin: CGFloat = 12
    private let sweepDuration = 1.45
    private var sweepStart: CFTimeInterval?
    private var measuredEnd: CFTimeInterval?
    private var width: CGFloat = 0
    private var state = State(fraction: nil, complete: false, reduceMotion: false)
    private var renderedState: State?

    private struct State: Equatable {
        let fraction: Double?
        let complete: Bool
        let reduceMotion: Bool
    }

    init() {
        super.init(frame: .zero)
        let root = SilentLayer()
        layer = root
        wantsLayer = true
        root.addSublayer(track)
        root.addSublayer(viewport)
        viewport.addSublayer(band)
        band.addSublayer(glow)
        band.addSublayer(fill)

        track.backgroundColor = NSColor.white.withAlphaComponent(0.13).cgColor
        track.cornerRadius = 2
        band.anchorPoint = .zero
        glow.shadowColor = AtlasColor.goldNS.cgColor
        glow.shadowRadius = 4
        glow.shadowOffset = .zero
        fill.anchorPoint = CGPoint(x: 0, y: 0.5)
        fill.position = CGPoint(x: 0, y: margin + 2)
        fill.cornerRadius = 2
        fill.masksToBounds = true
        fill.startPoint = CGPoint(x: 0, y: 0.5)
        fill.endPoint = CGPoint(x: 1, y: 0.5)
        fill.locations = [0, 0.72, 1]
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func update(fraction: Double?, complete: Bool, reduceMotion: Bool) {
        state = State(fraction: fraction, complete: complete, reduceMotion: reduceMotion)
        render()
    }

    override func layout() {
        super.layout()
        render()
    }

    private func render() {
        let newWidth = bounds.width
        let oldState = renderedState
        guard newWidth > 0, newWidth != width || oldState != state else { return }

        let now = CACurrentMediaTime()
        let previousFraction = oldState?.fraction == nil ? 0.12 :
            (fill.presentation()?.bounds.width ?? fill.bounds.width) / width
        let remaining = max(0, (measuredEnd ?? now) - now)
        width = newWidth
        renderedState = state

        track.frame = CGRect(x: 0, y: bounds.midY - 2, width: width, height: 4)
        viewport.frame = track.frame.insetBy(dx: 0, dy: -margin)
        viewport.masksToBounds = state.fraction == nil && !state.reduceMotion
        band.bounds = viewport.bounds
        glow.frame = band.bounds
        glow.shadowOpacity = state.complete ? 0.55 : 0.36
        fill.colors = [
            AtlasColor.nsColor(rgb: 0xF2995E, alpha: state.fraction == nil ? 0.18 : 1).cgColor,
            AtlasColor.goldNS.cgColor,
            AtlasColor.nsColor(rgb: 0xFFEDB2).cgColor,
        ]

        if let fraction = state.fraction {
            stopSweep()
            let duration = state.reduceMotion ? 0 :
                oldState == state ? remaining : (state.complete ? 0.45 : 0.2)
            setFill(width: width * fraction, from: width * previousFraction, duration: duration)
            measuredEnd = now + duration
        } else {
            measuredEnd = nil
            setFill(width: width * (state.reduceMotion ? 0.32 : 0.35))
            if state.reduceMotion {
                stopSweep()
            } else {
                startSweep()
            }
        }
    }

    private func setFill(width target: CGFloat, from: CGFloat = 0, duration: CFTimeInterval = 0) {
        fill.removeAnimation(forKey: "progress")
        glow.removeAnimation(forKey: "progress")
        fill.bounds = CGRect(x: 0, y: 0, width: target, height: 4)
        glow.shadowPath = shadowPath(width: target)
        guard duration > 0, from != target else { return }

        let resize = CABasicAnimation(keyPath: "bounds.size.width")
        resize.fromValue = from
        resize.toValue = target
        resize.duration = duration
        resize.timingFunction = CAMediaTimingFunction(name: .easeOut)
        fill.add(resize, forKey: "progress")

        let shadow = CABasicAnimation(keyPath: "shadowPath")
        shadow.fromValue = shadowPath(width: from)
        shadow.toValue = glow.shadowPath
        shadow.duration = duration
        shadow.timingFunction = resize.timingFunction
        glow.add(shadow, forKey: "progress")
    }

    private func shadowPath(width: CGFloat) -> CGPath {
        let frame = CGRect(x: -3, y: margin - 3, width: width + 6, height: 10)
        return CGPath(roundedRect: frame, cornerWidth: 5, cornerHeight: 5, transform: nil)
    }

    private func startSweep() {
        let start = sweepStart ?? (band.convertTime(CACurrentMediaTime(), from: nil) - 0.32)
        sweepStart = start
        let sweep = CABasicAnimation(keyPath: "position.x")
        sweep.fromValue = -width * 0.35
        sweep.toValue = width
        sweep.beginTime = start
        sweep.duration = sweepDuration
        sweep.repeatCount = .infinity
        sweep.timingFunction = CAMediaTimingFunction(name: .linear)
        band.add(sweep, forKey: "sweep")
    }

    private func stopSweep() {
        if sweepStart != nil {
            band.removeAnimation(forKey: "sweep")
            sweepStart = nil
        }
    }
}
