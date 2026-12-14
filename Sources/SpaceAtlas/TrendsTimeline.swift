import AtlasCore
import SwiftUI

/// Every readout follows a single record. UUIDs survive insertions, coalescing and history truncation.
struct TrendsTimeline: View {
    let trend: FolderTrend
    @State private var preview: UUID?
    @State private var pin: UUID?
    @State private var playing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var records: [FolderSizeRecord] { trend.history }
    private var current: Int {
        records.firstIndex { $0.id == (pin ?? preview) } ?? records.count - 1
    }
    private var reading: FolderSizeRecord { records[current] }
    private var complete: [Int64] { records.filter { !$0.isPartial }.map(\.allocated) }

    var body: some View {
        GeometryReader { geo in
            let small = geo.size.width < 550 || geo.size.height < 590
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: small ? 12 : 16) {
                        title(small: small).id("timeline")
                        VStack(spacing: 12) {
                            readout(small: small)
                            TrendsChart(records: records, selected: current, preview: { index in
                                guard pin == nil else { return }
                                preview = index.map { records[$0].id }
                            }, select: select)
                            .frame(height: min(300, max(128, geo.size.height * 0.26)))
                            controls
                            if complete.count != records.count {
                                Label("Partial scans may omit items. Rings mark these scans without comparing sizes.",
                                      systemImage: "circle")
                                    .font(.system(size: 11))
                                    .foregroundStyle(AtlasColor.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            } else if records.count == 1 {
                                Text("Scan again to see how this folder changes.").foregroundStyle(AtlasColor.secondary)
                            }
                            Divider().overlay(AtlasColor.stroke)
                            metrics
                        }
                        .padding(small ? 14 : 20)
                        .trendGlass(radius: 22, accent: AtlasColor.gold)
                        history {
                            withAnimation(reduceMotion ? nil : .smooth(duration: 0.32)) {
                                reader.scrollTo("timeline", anchor: .top)
                            }
                        }
                    }
                    .padding(.bottom, 24)
                }
                .scrollClipDisabled()
                .mask(Rectangle().padding(.horizontal, -12))
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .task(id: playing) {
            guard playing else { return }
            while !Task.isCancelled && playing {
                do { try await Task.sleep(for: .milliseconds(950)) } catch { return }
                guard playing, !Task.isCancelled else { return }
                if current + 1 < records.count {
                    pin = records[current + 1].id
                } else {
                    reset()
                }
            }
        }
        .onChange(of: records.map(\.id)) {
            preview = nil
            playing = false
            if !records.contains(where: { $0.id == pin }) { pin = nil }
        }
    }

    private func title(small: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(trend.displayName)
                .font(.system(size: small ? 30 : 38, design: .serif)).tracking(-1)
                .accessibilityAddTraits(.isHeader)
            Text(trend.latest.rootURL.path)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(AtlasColor.secondary)
        }
        .padding(.top, 3)
        .lineLimit(1).truncationMode(.middle)
        .help(trend.latest.rootURL.path)
        .shadow(color: .black.opacity(0.85), radius: 5, y: 2)
    }

    private func readout(small: Bool) -> some View {
        HStack(spacing: small ? 12 : 16) {
            TrendsClock(date: reading.recordedAt).frame(width: small ? 60 : 76, height: small ? 60 : 76)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(formatBytes(reading.allocated))
                        .font(.system(size: small ? 30 : 38, design: .serif))
                        .tracking(-1).foregroundStyle(AtlasColor.sunlight)
                        .contentTransition(.numericText(value: Double(reading.allocated)))
                        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: pin)
                        .help("\(reading.allocated.formatted()) bytes on disk")
                    Text("on disk").font(.system(size: 12)).foregroundStyle(AtlasColor.secondary)
                    Spacer(minLength: 0)
                    if reading.isPartial {
                        Label("Partial", systemImage: "exclamationmark.triangle").foregroundStyle(AtlasColor.gold)
                    } else if current > 0, let delta = reading.change(from: records[current - 1]) {
                        TrendsDeltaBadge(delta: delta).help("Change since the preceding scan")
                    }
                }
                .lineLimit(1).minimumScaleFactor(0.7)
                HStack(spacing: 6) {
                    Text(playing ? "Replay" : pin != nil ? "Pinned" : current == records.count - 1 ? "Latest" : "Preview")
                        .foregroundStyle(AtlasColor.gold)
                    Text("·")
                    Text(reading.recordedAt.formatted(date: .abbreviated, time: .standard))
                        .monospacedDigit()
                }
                .lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(AtlasColor.secondary).font(.system(size: 12))
            }
        }
    }

    private func select(_ index: Int, toggle: Bool = true) {
        guard records.indices.contains(index) else { return }
        let id = records[index].id
        pin = toggle && pin == id && !playing ? nil : id
        playing = false
        preview = nil
    }

    private func reset() {
        playing = false
        pin = nil
        preview = nil
    }

    private var controls: some View {
        HStack(spacing: 7) {
            Button(playing ? "Pause" : "Replay", systemImage: playing ? "pause.fill" : "play.fill") {
                if !playing {
                    preview = nil
                    if pin == nil || current == records.count - 1 { pin = records.first?.id }
                }
                playing.toggle()
            }
            .buttonStyle(AtlasButtonStyle())
            .disabled(records.count < 2)
            Spacer(minLength: 2)
            Button("Previous scan", systemImage: "chevron.left") { select(current - 1) }
                .disabled(current == 0).labelStyle(.iconOnly).help("Previous scan")
            Text("\(current + 1) of \(records.count)").monospacedDigit().frame(minWidth: 46)
            Button("Next scan", systemImage: "chevron.right") { select(current + 1) }
                .disabled(current == records.count - 1).labelStyle(.iconOnly).help("Next scan")
            Spacer(minLength: 2)
            if pin != nil {
                Button("Unpin", systemImage: "pin.slash", action: reset)
                    .buttonStyle(AtlasButtonStyle())
            } else {
                Label("Click to pin", systemImage: "pin").foregroundStyle(AtlasColor.secondary)
            }
        }
        .font(.system(size: 12, weight: .medium))
        .buttonStyle(AtlasButtonStyle())
        .lineLimit(1)
    }

    private var metrics: some View {
        HStack(spacing: 5) {
            metric("Logical size", formatBytes(reading.logical))
                .help("Total file lengths before accounting for how the volume stores them")
            metric("Files", reading.files.formatted())
            metric("Folders", reading.directories.formatted())
            metric("Low", complete.min().map(formatBytes) ?? "—")
            if let low = complete.min(), let peak = complete.max(),
               low != peak, formatBytes(low) == formatBytes(peak) {
                metric("Range", formatBytes(peak - low))
            } else {
                metric("Peak", complete.max().map(formatBytes) ?? "—")
            }
        }
    }

    private func metric(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.system(size: 11)).foregroundStyle(AtlasColor.secondary)
            Text(value).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.75).help(value)
                .contentTransition(.numericText())
                .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: pin)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func history(showChart: @escaping () -> Void) -> some View {
        LazyVStack(spacing: 2) {
            HStack {
                Text("SCAN HISTORY").tracking(1.4)
                Spacer()
                Text("ON DISK").tracking(1)
                Text("CHANGE").tracking(1).frame(width: 98, alignment: .trailing)
            }
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(AtlasColor.secondary)
            .padding(.horizontal, 10).padding(.vertical, 6)
            ForEach(records.indices.reversed(), id: \.self) { index in
                let record = records[index]
                Button {
                    select(index)
                    showChart()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: pin == record.id ? "pin.fill" : record.isPartial ? "circle" : "circle.fill")
                            .font(.system(size: 9)).frame(width: 12).foregroundStyle(AtlasColor.gold)
                            .accessibilityHidden(true)
                        Text(record.recordedAt.formatted(date: .abbreviated, time: .standard))
                            .foregroundStyle(AtlasColor.secondary)
                        Spacer(minLength: 0)
                        Text(formatBytes(record.allocated)).fontWeight(.semibold).monospacedDigit()
                        Group {
                            if record.isPartial {
                                Text("Partial").foregroundStyle(AtlasColor.gold)
                            } else if index > 0, let change = record.change(from: records[index - 1]) {
                                TrendsDeltaBadge(delta: change)
                            } else {
                                Text("—").foregroundStyle(AtlasColor.secondary)
                            }
                        }
                        .frame(width: 98, alignment: .trailing)
                    }
                    .font(.system(size: 12)).lineLimit(1).minimumScaleFactor(0.78)
                    .padding(.horizontal, 10).frame(height: 34)
                }
                .buttonStyle(AtlasRowStyle(selected: index == current))
                .accessibilityAddTraits(index == current ? .isSelected : [])
                .help(pin == record.id ? "Unpin scan" : "Pin scan on timeline")
            }
        }
        .padding(8)
        .trendGlass(radius: 17)
    }
}

/// A miniature local-time clock for the active reading, including seconds for closely spaced scans.
private struct TrendsClock: View {
    let date: Date
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var presented = false

    var body: some View {
        let time = Calendar.current.dateComponents([.hour, .minute, .second], from: date)
        let minutes = Double(time.minute ?? 0) + Double(time.second ?? 0) / 60
        let hours = Double((time.hour ?? 0) % 12) + minutes / 60
        ZStack {
            Circle().fill(AtlasColor.sunlight)
                .shadow(color: AtlasColor.amber.opacity(0.36), radius: 10)
            Circle().fill(RadialGradient(colors: [AtlasColor.panel, AtlasColor.canvas],
                                          center: .center, startRadius: 2, endRadius: 36)).padding(2)
            Canvas { context, size in
                context.translateBy(x: size.width / 2, y: size.height / 2)
                let radius = size.width / 2 - 5
                for index in 0..<60 {
                    let major = index.isMultiple(of: 5)
                    context.stroke(Path { path in
                        path.move(to: CGPoint(x: 0, y: -radius))
                        path.addLine(to: CGPoint(x: 0, y: -radius + (major ? 5 : 2)))
                    }, with: .color(AtlasColor.gold.opacity(major ? 1 : 0.52)), lineWidth: major ? 1.5 : 0.7)
                    context.rotate(by: .degrees(6))
                }
            }
            GeometryReader { proxy in
                let radius = proxy.size.width / 2
                hand(length: radius * 0.43, width: 3, degrees: hours * 30, color: AtlasColor.gold)
                hand(length: radius * 0.64, width: 2, degrees: minutes * 6, color: AtlasColor.ivory)
                hand(length: radius * 0.72, width: 1, degrees: Double(time.second ?? 0) * 6, color: AtlasColor.amber)
            }
            Circle().fill(AtlasColor.sunlight).frame(width: 6, height: 6)
        }
        .rotationEffect(.degrees(presented || reduceMotion ? 0 : -40))
        .animation(reduceMotion ? nil : .spring(duration: 0.54, bounce: 0.15), value: presented)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: date)
        .onAppear { presented = true }
        .accessibilityHidden(true)
    }

    private func hand(length: CGFloat, width: CGFloat, degrees: Double, color: Color) -> some View {
        Capsule().fill(color).frame(width: width, height: length)
            .offset(y: -length / 2).rotationEffect(.degrees(degrees))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
