import AtlasCore
import SwiftUI

/// A shared coordinate system keeps hover, keyboard selection and plotted events in sync.
/// Time always spans the full history, while only complete readings determine the size range.
private struct TrendsScale {
    let records: [FolderSizeRecord]
    let size: CGSize
    let low: Int64?
    let high: Int64?
    let left: CGFloat
    let right: CGFloat
    let rail: CGFloat
    let bottom: CGFloat
    let top: CGFloat = 14

    init(records: [FolderSizeRecord], size: CGSize) {
        self.records = records
        self.size = size
        let values = records.filter { !$0.isPartial }.map(\.allocated)
        low = values.min()
        high = values.max()
        left = values.isEmpty ? 16 : 80
        right = max(left, size.width - 16)
        rail = size.height - 28
        bottom = max(top, rail - 22)
    }

    func point(_ index: Int) -> CGPoint {
        let record = records[index]
        let first = records[0].recordedAt
        let span = records[records.count - 1].recordedAt.timeIntervalSince(first)
        let t = span > 0 ? record.recordedAt.timeIntervalSince(first) / span : 0.5
        let x = left + (right - left) * t
        guard !record.isPartial, let low, let high else { return CGPoint(x: x, y: rail) }
        let fraction = high == low ? 0.5 : Double(high - record.allocated) / Double(high - low)
        return CGPoint(x: x, y: top + (bottom - top) * fraction)
    }

    func nearest(to x: CGFloat) -> Int {
        records.indices.min { abs(point($0).x - x) < abs(point($1).x - x) } ?? 0
    }

    func axisLabel(_ date: Date) -> String {
        let first = records[0].recordedAt
        let last = records[records.count - 1].recordedAt
        if Calendar.current.isDate(first, inSameDayAs: last) {
            return date.formatted(date: .omitted, time: .standard)
        }
        return date.formatted(date: .abbreviated, time: .omitted)
    }
}

struct TrendsChart: View {
    let records: [FolderSizeRecord]
    let selected: Int
    let preview: (Int?) -> Void
    let select: (_ index: Int, _ toggle: Bool) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revealed = false
    @FocusState private var focused: Bool

    var body: some View {
        GeometryReader { proxy in
            let scale = TrendsScale(records: records, size: proxy.size)
            let cursor = scale.point(selected)
            ZStack(alignment: .topLeading) {
                Canvas { context, _ in
                    drawAxes(&context, scale)
                    drawTrace(&context, scale)
                }
                .mask(alignment: .leading) {
                    Rectangle().frame(width: revealed || reduceMotion ? proxy.size.width : 0)
                }
                cursorMark(partial: records[selected].isPartial)
                    .position(cursor)
                    .opacity(revealed || reduceMotion ? 1 : 0)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: selected)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): preview(scale.nearest(to: point.x))
                case .ended: preview(nil)
                }
            }
            .gesture(
                DragGesture(minimumDistance: 3)
                    .onChanged { drag in
                        focused = true
                        select(scale.nearest(to: drag.location.x), false)
                    }
                    .exclusively(before: SpatialTapGesture().onEnded { tap in
                        focused = true
                        select(scale.nearest(to: tap.location.x), true)
                    })
            )
        }
        .focusable()
        .focused($focused)
        .onKeyPress(.leftArrow) { step(-1); return .handled }
        .onKeyPress(.rightArrow) { step(1); return .handled }
        .onKeyPress(.space) { select(selected, true); return .handled }
        .onKeyPress(.return) { select(selected, true); return .handled }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("On-disk size over time")
        .accessibilityValue(accessibleReading)
        .accessibilityHint("Adjust to step between scans or activate to toggle the pin.")
        .accessibilityAction { select(selected, true) }
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: step(1)
            case .decrement: step(-1)
            @unknown default: break
            }
        }
        .onAppear {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.45)) { revealed = true }
        }
    }

    private var accessibleReading: String {
        let record = records[selected]
        return "Scan \(selected + 1) of \(records.count), \(record.recordedAt.formatted(date: .complete, time: .standard)), "
            + formatBytes(record.allocated) + (record.isPartial ? ", partial" : "")
    }

    private func step(_ delta: Int) {
        if records.indices.contains(selected + delta) { select(selected + delta, false) }
    }

    private func cursorMark(partial: Bool) -> some View {
        ZStack {
            Circle().fill(RadialGradient(colors: [AtlasColor.gold.opacity(0.52), .clear],
                                          center: .center, startRadius: 0, endRadius: 18))
            Circle().stroke(AtlasColor.gold.opacity(0.8), lineWidth: 1).frame(width: 22, height: 22)
            if partial {
                Circle().fill(AtlasColor.canvas).frame(width: 9, height: 9)
                    .overlay(Circle().stroke(AtlasColor.gold, lineWidth: 2))
            } else {
                Image(systemName: "sparkle").font(.system(size: 17)).foregroundStyle(AtlasColor.ivory)
            }
        }
        .frame(width: 36, height: 36)
        .shadow(color: AtlasColor.amber.opacity(0.72), radius: 5)
        .allowsHitTesting(false)
    }

    private func drawAxes(_ context: inout GraphicsContext, _ scale: TrendsScale) {
        func label(_ text: String, x: CGFloat, y: CGFloat, anchor: UnitPoint) {
            context.draw(Text(text).font(.system(size: 11).monospacedDigit()).foregroundColor(AtlasColor.secondary),
                         at: CGPoint(x: x, y: y), anchor: anchor)
        }
        func rule(y: CGFloat, title: String?) {
            if let title { label(title, x: scale.left - 14, y: y, anchor: .trailing) }
            context.stroke(Path { path in
                path.move(to: CGPoint(x: scale.left, y: y))
                path.addLine(to: CGPoint(x: scale.right, y: y))
            }, with: .color(AtlasColor.secondary.opacity(0.23)), style: StrokeStyle(dash: [3, 5]))
        }
        if let high = scale.high, let low = scale.low {
            // Avoid two identical axis labels for a small change on a large volume.
            let lower = formatBytes(low)
            let upper = formatBytes(high) == lower ? "+" + formatBytes(high - low) : formatBytes(high)
            rule(y: scale.top, title: high == low ? nil : upper)
            rule(y: (scale.bottom + scale.top) / 2, title: high == low ? lower : nil)
            rule(y: scale.bottom, title: high == low ? nil : lower)
        } else {
            let center = CGPoint(x: scale.size.width / 2, y: scale.rail * 0.42)
            context.draw(Text("No complete scans").font(.system(size: 21, design: .serif))
                .foregroundColor(AtlasColor.ivory), at: center)
            label("Select a ring to inspect a partial scan.", x: center.x, y: center.y + 24, anchor: .center)
        }
        let axis = scale.size.height - 7
        if records.count == 1 {
            label(scale.axisLabel(records[0].recordedAt), x: scale.point(0).x, y: axis, anchor: .center)
        } else {
            label(scale.axisLabel(records[0].recordedAt), x: scale.left, y: axis, anchor: .leading)
            label(scale.axisLabel(records[records.count - 1].recordedAt), x: scale.right, y: axis, anchor: .trailing)
        }
        context.stroke(Path { path in
            path.move(to: CGPoint(x: scale.left, y: scale.rail))
            path.addLine(to: CGPoint(x: scale.right, y: scale.rail))
        }, with: .color(AtlasColor.secondary.opacity(0.32)), lineWidth: 1)
    }

    private func drawTrace(_ context: inout GraphicsContext, _ scale: TrendsScale) {
        let gold = AtlasColor.gold
        var line = Path()
        var area = Path()
        var previous: CGPoint?
        for index in records.indices {
            guard !records[index].isPartial else { previous = nil; continue }
            let point = scale.point(index)
            if let previous {
                line.addLine(to: point)
                area.move(to: previous)
                area.addLine(to: point)
                area.addLine(to: CGPoint(x: point.x, y: scale.rail))
                area.addLine(to: CGPoint(x: previous.x, y: scale.rail))
                area.closeSubpath()
            } else { line.move(to: point) }
            previous = point
        }
        context.fill(area, with: .linearGradient(Gradient(colors: [gold.opacity(0.32), .clear]),
                     startPoint: .zero, endPoint: CGPoint(x: 0, y: scale.rail)))
        context.stroke(line, with: .color(gold.opacity(0.12)), lineWidth: 6)
        context.stroke(line, with: .color(gold), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
        for index in records.indices {
            let point = scale.point(index)
            let partial = records[index].isPartial
            if !partial {
                context.stroke(Path { path in
                    path.move(to: CGPoint(x: point.x, y: point.y))
                    path.addLine(to: CGPoint(x: point.x, y: scale.rail + 3))
                }, with: .color(gold.opacity(index == selected ? 0.8 : 0.18)), lineWidth: 1)
            }
            let mark = Path(ellipseIn: CGRect(x: point.x - 3.5, y: point.y - 3.5, width: 7, height: 7))
            context.fill(mark, with: .color(partial ? AtlasColor.canvas : AtlasColor.ivory))
            context.stroke(mark, with: .color(gold), lineWidth: 1.3)
        }
    }
}
