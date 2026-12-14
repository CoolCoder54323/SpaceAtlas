import AtlasCore
import SwiftUI

struct TrendsView: View {
    let model: AtlasModel
    @State private var selectedPath: String?
    @State private var trends: [FolderTrend]?
    @State private var loadFailed = false
    @State private var retry = 0
    @State private var query = ""
    @State private var sort = TrendsOrder.largest
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            let margin: CGFloat = geo.size.width < 900 ? 16 : 26
            let populated = trends?.isEmpty == false && !loadFailed
            VStack(spacing: 8) {
                header(populated: populated)
                if let trends, populated {
                    folderBrowser(trends, width: geo.size.width, margin: margin)
                        .padding(.top, 8)
                } else {
                    placeholder
                }
            }
            .padding(.horizontal, margin)
            .background {
                AtlasBackdrop(scene: .trends, emphasis: populated ? 0.49 : 0.85)
                LinearGradient(colors: [AtlasColor.canvas.opacity(0.68), .clear],
                               startPoint: .leading, endPoint: .trailing)
                LinearGradient(colors: [AtlasColor.canvas.opacity(0.74), .clear],
                               startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.2))
            }
        }
        .task(id: [model.trendRevision, retry]) {
            do {
                let updated = try await model.trendStore.trends()
                guard !Task.isCancelled else { return }
                if !updated.contains(where: { $0.id == selectedPath }) {
                    selectedPath = Self.initialFolder(in: updated)?.id
                }
                trends = updated
                loadFailed = false
            } catch {
                if !Task.isCancelled { loadFailed = true }
            }
        }
    }

    private func folderBrowser(_ trends: [FolderTrend], width: CGFloat, margin: CGFloat) -> some View {
        let matches = sort.matches(trends, query: query)
        let selected = matches.first { $0.id == selectedPath } ?? matches.first
        return HStack(spacing: margin) {
            TrendsFolders(folders: matches, selected: selected?.id, query: $query, sort: $sort) {
                selectedPath = $0
            }
            .frame(width: min(352, max(254, width * 0.31)))
            .padding(.bottom, margin)
            if let selected {
                TrendsTimeline(trend: selected)
                    .id(selected.id)
                    .transition(.opacity)
            } else {
                noMatches
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: selected?.id)
    }

    /// Prefer a measured change for the first chart, even if the largest volume has partial scans.
    static func initialFolder(in trends: [FolderTrend]) -> FolderTrend? {
        var comparable: FolderTrend?
        for trend in trends {
            for (previous, next) in zip(trend.history, trend.history.dropFirst()) {
                guard let delta = next.change(from: previous) else { continue }
                if delta != 0 { return trend }
                if comparable == nil { comparable = trend }
            }
        }
        return comparable ?? trends.first
    }

    private func header(populated: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "moon.stars.fill")
                .font(.system(size: 25, weight: .light))
                .foregroundStyle(AtlasColor.sunlight)
                .shadow(color: AtlasColor.amber.opacity(0.5), radius: 8)
                .accessibilityHidden(true)
            TrendsTitle(lead: "Folder", emphasis: "History", size: 30)
            Spacer(minLength: 4)
            if model.trendSaveFailed {
                Label("Couldn’t save the latest scan", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(AtlasColor.gold)
            } else if model.scanning {
                Label("Scan in progress", systemImage: "waveform")
                    .foregroundStyle(AtlasColor.secondary)
            }
            Button {
                model.showTrends = false
            } label: {
                Label(model.target == nil || model.showingWelcome ? "Back to Overview" : "Back to Scan",
                      systemImage: "chevron.left")
                    .padding(.horizontal, 14).frame(height: 34)
            }
            .buttonStyle(TrendsTileStyle(radius: 11))
            .keyboardShortcut(.cancelAction)
            if populated {
                Button("New Scan", systemImage: "plus", action: model.chooseFolder)
                    .buttonStyle(AtlasButtonStyle(prominent: true))
            }
        }
        .font(.system(size: 12, weight: .medium))
        .atlasHeader()
    }

    @ViewBuilder private var placeholder: some View {
        if loadFailed || trends != nil {
            VStack(alignment: .leading, spacing: 16) {
                if loadFailed {
                    TrendsTitle(lead: "History", emphasis: "unavailable", size: 50)
                    Text("Couldn’t read your saved folder history. The original file is unchanged.")
                    Button("Try Again", systemImage: "arrow.clockwise") { retry += 1 }
                        .buttonStyle(AtlasButtonStyle(prominent: true))
                } else {
                    TrendsTitle(lead: "Your first", emphasis: "scan", size: 50)
                    Text("Scan a folder to save its size and the sizes of its largest subfolders. Scan the same folder again to see its history.")
                    Button("New Scan", systemImage: "plus", action: model.chooseFolder)
                        .buttonStyle(AtlasButtonStyle(prominent: true))
                }
            }
            .foregroundStyle(AtlasColor.ivory)
            .font(.system(size: 15))
            .lineSpacing(4)
            .shadow(color: .black.opacity(0.75), radius: 6)
            .frame(maxWidth: 390, alignment: .leading)
            .padding(.leading, 36)
            .padding(.top, 80)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        } else {
            ProgressView("Reading folder history…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var noMatches: some View {
        VStack(spacing: 12) {
            Text("No matching folders").font(.system(size: 26, design: .serif))
            Button("Clear Search") { query = "" }.buttonStyle(AtlasButtonStyle())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension FolderTrend {
    var isBootVolume: Bool { ["/", "/System/Volumes/Data"].contains(latest.rootURL.path) }
    var displayName: String { isBootVolume ? "Macintosh HD" : latest.rootURL.lastPathComponent }
}

enum TrendsOrder: String, CaseIterable {
    case largest = "Largest"
    case recent = "Latest scan", name = "Name", count = "Most scans"

    func matches(_ folders: [FolderTrend], query: String) -> [FolderTrend] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = term.isEmpty ? folders : folders.filter {
            $0.latest.rootURL.path.localizedStandardContains(term) || $0.displayName.localizedStandardContains(term)
        }
        switch self {
        case .largest: return result // Store order
        case .recent: return result.sorted { $0.latest.recordedAt > $1.latest.recordedAt }
        case .name: return result.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        case .count: return result.sorted { $0.history.count > $1.history.count }
        }
    }
}

private struct TrendsFolders: View {
    let folders: [FolderTrend]
    let selected: String?
    @Binding var query: String
    @Binding var sort: TrendsOrder
    let select: (String) -> Void
    @FocusState private var searching: Bool

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("TRACKED · \(folders.count)").tracking(1.3)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(AtlasColor.gold)
                    .accessibilityLabel("\(folders.count) tracked folders")
                Spacer()
                Picker("Sort folders", selection: $sort) {
                    ForEach(TrendsOrder.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden().pickerStyle(.menu).fixedSize().controlSize(.small)
                .accessibilityLabel("Sort folders")
            }
            .padding(.horizontal, 16).padding(.top, 16)
            HStack(spacing: 7) {
                Button("Find folder", systemImage: "magnifyingglass") { searching = true }
                    .labelStyle(.iconOnly).buttonStyle(.plain)
                    .keyboardShortcut("f")
                    .help("Find folder (⌘F)")
                TextField("Search folders", text: $query)
                    .textFieldStyle(.plain)
                    .focused($searching)
                    .onKeyPress(.upArrow) { move(-1) }
                    .onKeyPress(.downArrow) { move(1) }
                    .onSubmit {
                        if let selected { select(selected) }
                        searching = false
                    }
                if !query.isEmpty {
                    Button("Clear search", systemImage: "xmark.circle.fill") { query = "" }
                        .labelStyle(.iconOnly).buttonStyle(.plain)
                }
            }
            .font(.system(size: 12))
            .padding(.horizontal, 10).frame(height: 32)
            .background(AtlasColor.canvas.opacity(0.6), in: RoundedRectangle(cornerRadius: 9))
            .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(searching ? AtlasColor.gold : AtlasColor.stroke) }
            .padding(.horizontal, 12)
            Divider().overlay(AtlasColor.stroke)
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(folders) { trend in
                            let active = trend.id == selected
                            Button { select(trend.id) } label: {
                                row(trend, active: active)
                            }
                            .buttonStyle(AtlasRowStyle(selected: active))
                            .accessibilityAddTraits(active ? .isSelected : [])
                            .help(trend.latest.rootURL.path + "\n" + trend.latest.recordedAt.formatted())
                        }
                    }
                    .padding(.horizontal, 9).padding(.bottom, 10)
                }
                .onChange(of: folders.map(\.id), initial: true) {
                    if let selected { reader.scrollTo(selected) }
                }
                .onChange(of: selected) {
                    if let selected { reader.scrollTo(selected) }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .trendGlass(radius: 20)
    }

    private func move(_ offset: Int) -> KeyPress.Result {
        guard let index = folders.firstIndex(where: { $0.id == selected }),
              folders.indices.contains(index + offset) else { return .ignored }
        select(folders[index + offset].id)
        return .handled
    }

    private func row(_ trend: FolderTrend, active: Bool) -> some View {
        let record = trend.latest
        return HStack(spacing: 8) {
            Image(systemName: trend.isBootVolume ? "internaldrive.fill" : "folder.fill")
                .foregroundStyle(active ? AtlasColor.gold : AtlasColor.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(trend.displayName).font(.system(size: 13, weight: .medium))
                Text(record.rootURL.path)
                    .font(.system(size: 11)).foregroundStyle(AtlasColor.secondary)
            }
            .lineLimit(1).truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
            if trend.history.count > 1 && trend.history.suffix(12).contains(where: { !$0.isPartial }) {
                ViewThatFits {
                    TrendPlot(records: Array(trend.history.suffix(12)))
                        .frame(width: 40, height: 21)
                    Color.clear.frame(width: 0)
                }
                .accessibilityHidden(true)
            }
            VStack(alignment: .trailing, spacing: 3) {
                Text(formatBytes(record.allocated))
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                if record.isPartial {
                    Text("Partial").font(.caption).foregroundStyle(AtlasColor.gold)
                } else if let change = trend.change {
                    TrendsDeltaBadge(delta: change)
                }
            }
            .fixedSize()
        }
        .padding(.horizontal, 10).frame(height: 53)
        .overlay {
            if active { RoundedRectangle(cornerRadius: 6).strokeBorder(AtlasColor.gold.opacity(0.6)) }
        }
    }
}

struct TrendsDeltaBadge: View {
    let delta: Int64

    var body: some View {
        if delta == 0 {
            Text("No change").font(.caption).foregroundStyle(AtlasColor.secondary)
        } else {
            HStack(spacing: 3) {
                Image(systemName: delta > 0 ? "arrow.up" : "arrow.down")
                    .font(.system(size: 9, weight: .bold))
                Text(formatBytes(abs(delta))).monospacedDigit()
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(delta > 0 ? Color(rgb: 0xFF998C) : Color(rgb: 0x79D7B1))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel((delta > 0 ? "Increased by " : "Decreased by ") + formatBytes(abs(delta)))
        }
    }
}

/// A sparkline for a folder row. Missing measurements break the line.
struct TrendPlot: View {
    let records: [FolderSizeRecord]

    var body: some View {
        Canvas { context, size in
            guard let start = records.first?.recordedAt, let end = records.last?.recordedAt else { return }
            let sizes = records.filter { !$0.isPartial }.map(\.allocated)
            guard let low = sizes.min(), let high = sizes.max() else { return }
            let duration = end.timeIntervalSince(start)
            let inset: CGFloat = 2
            let width = size.width - inset * 2
            let height = size.height - inset * 2
            var previous: CGPoint?
            for record in records {
                guard !record.isPartial else { previous = nil; continue }
                let x = duration > 0 ? record.recordedAt.timeIntervalSince(start) / duration : 0.5
                let y = high == low ? 0.5 : Double(high - record.allocated) / Double(high - low)
                let point = CGPoint(x: inset + width * x, y: inset + height * y)
                if let previous {
                    var line = Path()
                    line.move(to: previous)
                    line.addLine(to: point)
                    var area = line
                    area.addLine(to: CGPoint(x: point.x, y: size.height))
                    area.addLine(to: CGPoint(x: previous.x, y: size.height))
                    area.closeSubpath()
                    context.fill(area, with: .linearGradient(
                        Gradient(colors: [AtlasColor.gold.opacity(0.27), .clear]),
                        startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                    context.stroke(line, with: .color(AtlasColor.gold), lineWidth: 1.3)
                }
                if previous == nil || record.id == records.last?.id {
                    let radius: CGFloat = 1.6
                    context.fill(Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius,
                                                        width: 2 * radius, height: 2 * radius)),
                                 with: .color(AtlasColor.gold))
                }
                previous = point
            }
        }
        .accessibilityLabel("On-disk size over time. Scan values are listed in scan history.")
    }
}
