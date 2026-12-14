import SwiftUI

enum DialGeometry {
    // The fill, ticks, percentage, and star orbit grow together from one seed.
    static func scale(_ reveal: CGFloat) -> CGFloat { 0.072 + 0.928 * reveal }
}

struct DialPalette: Equatable {
    let highlight: Color
    let accent: Color
    let shadow: Color
    let midtone: Color

    static let lightGreen = DialPalette(highlight: Color(rgb: 0xD9FFE1), accent: Color(rgb: 0xA7F5B7),
                                        shadow: Color(rgb: 0x6AE3A1), midtone: Color(rgb: 0x91F0AC))
    static let gold = DialPalette(highlight: Color(rgb: 0xFFF1C1), accent: AtlasColor.gold,
                                  shadow: AtlasColor.amber, midtone: Color(rgb: 0xFFBF70))
    static let coral = DialPalette(highlight: Color(rgb: 0xFFB19E), accent: Color(rgb: 0xFF8376),
                                   shadow: Color(rgb: 0xF55055), midtone: Color(rgb: 0xFF6C68))

    static func forUsage(_ fraction: Double, scanning: Bool) -> Self {
        // A nearly complete scan doesn't mean the drive is nearly full.
        if scanning { return .gold }
        if fraction < 0.40 { return .lightGreen }
        return fraction < 0.90 ? .gold : .coral
    }
}

/// The outgoing dial keeps the reading the user clicked, even if the scan
/// completes while the treemap is opening.
struct DialReading {
    let paused: Bool
    let measuring: Bool
    let inspecting: Bool
    let live: Bool
    let blocked: Bool
    let estimate: Double?
    let bytes: Int64
    let entries: Int

    @MainActor init(model: AtlasModel, drive: Location?) {
        inspecting = drive.map(model.dialShowsScan) == true
        live = inspecting && model.scanning
        blocked = model.blockedScanURL != nil
        paused = model.tour.step == .paused
        measuring = model.tour.step == .measuring
        if paused {
            estimate = FirstScanTour.pauseFraction
        } else if measuring {
            estimate = min(FirstScanTour.pauseFraction, model.estimatedScanFraction ?? 0)
        } else {
            estimate = model.estimatedScanFraction
        }
        bytes = model.progress?.bytes ?? 0
        entries = model.progress?.entries ?? 0
    }
}

struct VolumeDial: View, Animatable {
    let reading: DialReading
    let drive: Location
    let usage: VolumeUsage
    var reveal: CGFloat
    let burst: Int
    let action: () -> Void

    @State private var hover: CGPoint?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated var animatableData: CGFloat {
        get { reveal }
        set { reveal = newValue }
    }

    private var inspecting: Bool { reading.inspecting }
    private var live: Bool { reading.live }
    private var used: Double { Double(usage.used) / Double(max(1, usage.capacity)) }
    private var palette: DialPalette { .forUsage(used, scanning: live) }
    private var prompt: String {
        if reading.measuring { return "Scanning…" }
        if live { return "Click to see" }
        if inspecting { return reading.blocked ? "Review access" : "View map" }
        return "Click to scan"
    }

    private var actionLabel: String {
        if reading.measuring { return prompt }
        if reading.paused { return "Open the paused treemap" }
        if live { return "Click to see the live treemap" }
        return inspecting ? prompt : "Scan \(drive.title)"
    }

    var body: some View {
        GeometryReader { proxy in
            let side = proxy.size.width
            let estimate = live ? reading.estimate : nil
            let fraction = live ? (estimate ?? 0) : used
            let lit = hover != nil || live
            Button(action: action) {
                ZStack {
                    StorageRing(fraction: fraction * reveal, highlighted: lit, palette: palette)
                        .animation(reduceMotion ? nil : .smooth(duration: 0.27), value: fraction)
                    if reveal < 0.6 {
                        Circle()
                            .fill(palette.accent.opacity(0.44))
                            .overlay(Circle().stroke(AtlasColor.ivory, lineWidth: 6))
                            .shadow(color: palette.accent, radius: 42)
                            .padding(side * 0.06)
                            .opacity(max(0, 1 - reveal / 0.6))
                    }
                    readout(side: side, estimate: estimate)
                }
                .scaleEffect(DialGeometry.scale(reveal) * (hover == nil || reduceMotion ? 1 : 1.018))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.19), value: hover != nil)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(reading.measuring)
            .overlay { DialStars(reveal: reveal, hover: hover, burst: burst, scanning: live) }
            .contentShape(Circle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): hover = point
                case .ended: hover = nil
                }
            }
            .help(actionLabel)
            .accessibilityIdentifier("volumeDial")
            .accessibilityLabel(actionLabel)
            .accessibilityValue(live ? "\(formatBytes(reading.bytes)) scanned"
                : "\(formatBytes(usage.used)) of \(formatBytes(usage.capacity)) used")
        }
    }

    private func readout(side: CGFloat, estimate: Double?) -> some View {
        let entrance = max(0, min(1, (reveal - 0.62) / 0.36))
        return VStack(spacing: side * 0.019) {
            Image(systemName: drive.icon).font(.system(size: side * 0.054))
                .foregroundStyle(palette.accent)
            Text(drive.title).font(.system(size: 14, weight: .medium))
                .lineLimit(1).truncationMode(.middle)
            Group {
                if live, let estimate {
                    Text("≈\(estimate, format: .percent.precision(.fractionLength(0)))")
                } else if live {
                    Text(formatBytes(reading.bytes))
                } else {
                    Text(used * reveal, format: .percent.precision(.fractionLength(0)).rounded(rule: .down))
                }
            }
            .font(.system(size: side * 0.15, design: .serif))
            .tracking(-2)
            .monospacedDigit()
            .lineLimit(1).minimumScaleFactor(0.52)
            Group {
                Text(live ? (estimate == nil ? "Scanned" : "\(formatBytes(reading.bytes)) scanned")
                    : "\(formatBytes(usage.used)) of \(formatBytes(usage.capacity)) used")
                    .foregroundStyle(AtlasColor.ivory.opacity(0.86))
                Text(live ? "\(reading.entries.formatted()) items found"
                    : "\(formatBytes(usage.free)) available")
                    .fontWeight(.medium)
            }
            .font(live ? .system(size: 13).monospacedDigit() : .system(size: 13))
            .minimumScaleFactor(0.8).lineLimit(1)
            HStack(spacing: side * 0.019) {
                if reading.measuring {
                    Label(prompt, systemImage: "waveform.path.ecg")
                } else if live {
                    Image(systemName: "map.fill")
                    Text(prompt)
                    Image(systemName: "arrow.up.right").imageScale(.small)
                } else {
                    Label(prompt, systemImage: inspecting ? "arrow.up.right" : "cursorarrow.click")
                }
            }
            .font(.system(size: min(14, side * 0.046), weight: .semibold))
            .lineLimit(1)
            .foregroundStyle(AtlasColor.canvas)
            .padding(.horizontal, side * 0.044)
            .padding(.vertical, side * 0.021)
            .background {
                if live && !reading.measuring {
                    LiveMapGlow(hovered: hover != nil, reduceMotion: reduceMotion)
                } else {
                    Capsule()
                        .fill(hover == nil ? palette.accent : palette.highlight)
                        .shadow(color: palette.accent.opacity(hover == nil ? 0.22 : 0.55), radius: 8)
                }
            }
            .padding(.top, side * 0.012)
            .offset(y: 12 * (1 - entrance))
            .opacity(entrance)
        }
        .frame(width: side * 0.65)
        .opacity(max(0, min(1, (reveal - 0.19) * 2.5)))
    }
}

private struct LiveMapGlow: View {
    let hovered: Bool
    let reduceMotion: Bool
    @State private var started = Date.now

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { tick in
            let phase = (tick.date.timeIntervalSince(started) / 2.4).truncatingRemainder(dividingBy: 1)
            let pulse = reduceMotion ? 0.65 : 0.5 - 0.5 * cos(phase * 2 * .pi)
            Capsule()
                .fill(AtlasColor.sunlight)
                .overlay {
                    if !reduceMotion {
                        let x = phase * 2.4 - 0.7
                        Capsule().fill(LinearGradient(
                            colors: [.clear, .white.opacity(0.68), .clear],
                            startPoint: UnitPoint(x: x - 0.22, y: 0.2),
                            endPoint: UnitPoint(x: x + 0.22, y: 0.8)
                        ))
                    }
                }
                .overlay { Capsule().strokeBorder(.white.opacity(hovered ? 1 : 0.45 + 0.45 * pulse), lineWidth: 1.2) }
                .shadow(color: AtlasColor.gold.opacity(hovered ? 0.95 : 0.5 + 0.35 * pulse), radius: 3 + 3 * pulse)
                .shadow(color: AtlasColor.amber.opacity(0.4 + 0.48 * pulse), radius: 9 + 9 * pulse)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct StorageRing: View {
    let fraction: Double
    let highlighted: Bool
    let palette: DialPalette

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            let width = side * 0.024
            ZStack {
                Circle()
                    .fill(RadialGradient(
                        colors: [AtlasColor.canvas.opacity(0.97), AtlasColor.rail.opacity(0.93), Color(rgb: 0x244872).opacity(0.78)],
                        center: .center, startRadius: side * 0.11, endRadius: side * 0.46
                    ))
                    .overlay { Circle().stroke(.white.opacity(0.14), lineWidth: width) }
                AtlasGrain().opacity(0.46).clipShape(Circle())
                Circle()
                    .inset(by: width * 1.6)
                    .stroke(palette.accent.opacity(0.46),
                            style: StrokeStyle(lineWidth: width * 0.55, dash: [1, side * 0.017]))
                Circle()
                    .trim(from: 0, to: fraction)
                    .stroke(
                        AngularGradient(colors: [
                            palette.highlight, palette.accent, palette.shadow, palette.midtone, palette.highlight
                        ], center: .center),
                        style: StrokeStyle(lineWidth: width, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .shadow(color: palette.accent.opacity(0.7), radius: width * 0.65)
                    .shadow(color: palette.shadow.opacity(highlighted ? 0.7 : 0.42), radius: width * 2.8)
            }
            .padding(side * 0.06)
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}
