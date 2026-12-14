import AtlasCore
import SwiftUI

enum ScanDisplay: String, CaseIterable {
    case sunburst = "Sunburst"
    case treemap = "Treemap"
}

struct ScanWorkspace: View {
    @Bindable var model: AtlasModel
    let result: ScanResult
    let orderedItems: [Int]
    let selection: Int?
    let scope: URL
    let display: ScanDisplay
    let completedRefresh: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var search = ""
    @State private var selectedFolder: URL?
    @State private var sunburstCache = SunburstLayoutCache()

    private var active: ScanNode { result.nodes[0] }
    private var rows: [Int] {
        guard !search.isEmpty else { return orderedItems }
        return orderedItems.filter { result.nodes[$0].name.localizedStandardContains(search) }
    }

    private struct SunburstKey: Equatable {
        let scope: URL
        let rootURL: URL
        let itemCount: Int
        let rootAllocated: Int64
        let rootLogical: Int64
        let hierarchyURL: URL?
        let hierarchyCount: Int
        let metric: SizeMetric
        let volumeUsed: Int64?
        let lastScannedAt: Date?
        let showingListing: Bool
        let display: ScanDisplay
    }

    private final class SunburstLayoutCache {
        private var lastKey: SunburstKey?
        private var cached: SunburstLayout?

        func resolve(key: SunburstKey, compute: () -> SunburstLayout?) -> SunburstLayout? {
            if let lastKey, lastKey == key { return cached }
            let layout = compute()
            lastKey = key
            cached = layout
            return layout
        }
    }

    var body: some View {
        let hierarchy = display == .sunburst ? model.overviewHierarchy : nil
        let usage = model.isAtRoot ? model.volumeUsage : nil
        let volumeUsed = model.lastScannedAt == nil ? nil : usage?.used
        let sunburstKey = SunburstKey(
            scope: scope,
            rootURL: result.rootURL,
            itemCount: orderedItems.count,
            rootAllocated: active.allocated,
            rootLogical: active.logical,
            hierarchyURL: hierarchy?.rootURL,
            hierarchyCount: hierarchy?.nodes.count ?? 0,
            metric: model.metric,
            volumeUsed: volumeUsed,
            lastScannedAt: model.lastScannedAt,
            showingListing: model.showingListing,
            display: display
        )
        let layout = sunburstCache.resolve(key: sunburstKey) {
            display == .sunburst && !model.showingListing
                ? SunburstLayout(scan: result, orderedItems: orderedItems, hierarchy: hierarchy,
                                 metric: model.metric, volumeUsed: volumeUsed)
                : nil
        }
        let folder = selectedFolderIndex(in: hierarchy, layout: layout)

        return HStack(spacing: 0) {
            overview(layout: layout, hierarchy: hierarchy, folder: folder, usage: usage)
            if !model.tour.guidingMap {
                Rectangle().fill(AtlasColor.stroke).frame(width: 1)
                inspector(layout: layout, hierarchy: hierarchy, folder: folder, usage: usage).frame(width: 286)
            }
        }
        .onChange(of: scope) { _, _ in
            search = ""
            selectedFolder = nil
        }
        .onChange(of: display) { _, _ in selectedFolder = nil }
        .onChange(of: completedRefresh) { selectedFolder = nil }
        .onChange(of: selection) { _, selection in
            if selection != nil { selectedFolder = nil }
        }
    }

    private func overview(layout: SunburstLayout?, hierarchy: ScanResult?, folder: Int?, usage: VolumeUsage?) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if !model.tour.guidingMap {
                WorkspaceOverviewHeader(
                    title: model.label(scope),
                    model: model,
                    showStats: display == .treemap,
                    metricLabel: model.metric.rawValue,
                    metricValue: model.showingListing ? "—" : formatBytes(model.metric.value(active)),
                    itemCount: active.children.count.formatted(),
                    largest: model.showingListing ? nil : orderedItems.first.map { result.nodes[$0] },
                    freeBytes: usage.map { formatBytes($0.free) }
                )
            }

            // Blend only the maps when changing locations. The header and item
            // list switch atomically, and folder drills retain the same stage.
            ZStack {
                if model.tour.practicing {
                    TourPracticeView(model: model)
                } else {
                    visualization(layout: layout, hierarchy: hierarchy, folder: folder, usage: usage)
                        .id(model.target?.id)
                        .transition(.opacity)
                }
            }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.23), value: model.target?.id)
                .opacity(model.refreshingURL == scope ? 0.56 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.26), value: model.refreshingURL)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(LinearGradient(colors: [AtlasColor.canvas.opacity(0.45), AtlasColor.rail.opacity(0.35)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                }
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(AtlasColor.stroke) }
            if !model.tour.guidingMap {
                WorkspaceStatusBar(model: model, result: result, active: active, display: display)
            }
        }
        .padding(24)
        .background {
            LinearGradient(colors: [AtlasColor.canvas.opacity(0.79), .clear, AtlasColor.canvas.opacity(0.82)],
                           startPoint: .top, endPoint: .bottom)
        }
    }

    @ViewBuilder
    private func visualization(layout: SunburstLayout?, hierarchy: ScanResult?, folder: Int?, usage: VolumeUsage?) -> some View {
        if display == .treemap {
            MapView(model: model, result: result, indices: orderedItems, selection: selection, scope: scope,
                    completedRefresh: completedRefresh)
        } else {
            let reduceMotion = self.reduceMotion
            let showsUsed = model.metric == .disk && model.lastScannedAt != nil
                && usage.map { (layout?.measured ?? 0) <= $0.used } == true
            SunburstView(model: model, layout: layout, totalLabel: showsUsed ? "Used space" : model.metric.rawValue,
                         waiting: model.scanningCurrentFolder, selection: folder.map(SunburstLayout.Sector.ID.folder)
                            ?? selection.map(SunburstLayout.Sector.ID.item)) { sector in
                selectedFolder = nil
                switch sector {
                case .item(let index):
                    if let current = liveItemIndex(index) { model.select(current) }
                case .folder(let index):
                    model.selection = nil
                    selectedFolder = hierarchy?.url(for: index)
                default:
                    model.selection = nil
                }
            } open: { sector, anchor in
                switch sector {
                case .item(let index):
                    if let current = liveItemIndex(index) { model.open(current, anchor: anchor) }
                case .folder(let index):
                    if let hierarchy { openFolder(index, in: hierarchy, anchor: anchor) }
                default: break
                }
            }
            .keyframeAnimator(initialValue: 1.0, trigger: completedRefresh) { view, amount in
                view.scaleEffect(reduceMotion ? 1 : amount)
                    .opacity(reduceMotion ? 1 : min(1, amount * 1.4))
            } keyframes: { _ in
                CubicKeyframe(0.32, duration: 0.18)
                SpringKeyframe(1, duration: 0.78, spring: .bouncy)
            }
        }
    }

    private func inspector(layout: SunburstLayout?, hierarchy: ScanResult?, folder: Int?, usage: VolumeUsage?) -> some View {
        let displayed = rows
        return VStack(spacing: 0) {
            WorkspaceInspectorHeader(
                title: display == .sunburst ? "Breakdown" : "Items",
                count: displayed.count.formatted(),
                search: $search
            )
            Divider().overlay(AtlasColor.stroke)

            if displayed.isEmpty {
                Text(search.isEmpty ? "This folder has no scanned items" : "No matching items")
                    .font(.system(size: 12))
                    .foregroundStyle(AtlasColor.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                InspectorTableView(
                    model: model,
                    result: result,
                    rows: displayed,
                    scope: scope,
                    selection: selection,
                    layout: layout,
                    onSelect: { index in
                        selectedFolder = nil
                        model.select(index)
                    },
                    onOpen: { index in
                        model.open(index)
                    }
                )
            }

            if display == .sunburst {
                sunburstLegend(layout: layout, usage: usage)
            }
            Divider().overlay(AtlasColor.stroke)
            if let folder, let hierarchy {
                folderDetail(folder, in: hierarchy)
            } else if let index = selection {
                detail(index)
            } else {
                Label("Select an item to inspect it", systemImage: "cursorarrow")
                    .font(.system(size: 12))
                    .foregroundStyle(AtlasColor.secondary)
                    .padding(15)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background {
            AtlasGrain().opacity(0.45)
            LinearGradient(colors: [AtlasColor.rail.opacity(0.91), AtlasColor.canvas.opacity(0.86)],
                           startPoint: .top, endPoint: .bottom)
        }
    }

    private func sunburstLegend(layout: SunburstLayout?, usage: VolumeUsage?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let remainder = layout?.sectors.first(where: { $0.id == .remainder(nil) }) {
                legendRow(remainder.name, bytes: remainder.bytes, color: SunburstView.remainderColor)
            }
            if let layout, layout.otherUsed > 0 {
                legendRow("Other used space", bytes: layout.otherUsed, color: SunburstView.otherUsedColor)
                    .help("The difference between volume-reported usage and the measured allocation. It can include system data, snapshots, and unreadable entries.")
            }
            if let usage {
                if layout?.otherUsed ?? 0 > 0 { Divider().overlay(AtlasColor.stroke) }
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.14))
                        Capsule().fill(AtlasColor.gold.opacity(0.65))
                            .frame(width: geometry.size.width * Double(usage.used) / Double(usage.capacity))
                    }
                }
                .frame(height: 4)
                .accessibilityHidden(true)
                legendRow("Volume used", bytes: usage.used)
                legendRow("Free space", bytes: usage.free)
                if let available = usage.availableForImportantUsage, available > usage.free {
                    legendRow("Available for important files", bytes: available)
                        .help("macOS’s estimate of capacity available for important files.")
                }
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(AtlasColor.secondary)
        .padding(.horizontal, 15)
        .padding(.vertical, usage != nil || layout?.sectors.contains { $0.id == .remainder(nil) } == true ? 11 : 0)
    }

    private func legendRow(_ title: String, bytes: Int64, color: Color? = nil) -> some View {
        HStack(spacing: 7) {
            if let color {
                Circle().fill(color).frame(width: 7, height: 7)
            }
            Text(title).lineLimit(1)
            Spacer(minLength: 4)
            Text(formatBytes(bytes)).monospacedDigit()
                .foregroundStyle(AtlasColor.ivory)
        }
        .accessibilityElement(children: .combine)
    }

    private func selectedFolderIndex(in hierarchy: ScanResult?, layout: SunburstLayout?) -> Int? {
        guard let selectedFolder, let hierarchy, let layout else { return nil }
        for sector in layout.sectors {
            if case .folder(let index) = sector.id, hierarchy.url(for: index) == selectedFolder { return index }
        }
        return nil
    }

    private func liveItemIndex(_ index: Int) -> Int? {
        guard let current = model.result, current.rootURL == result.rootURL else { return nil }
        let old = result.nodes[index]
        return current.nodes[0].children.first {
            let item = current.nodes[$0]
            return old.name == item.name && item.identity == old.identity
        }
    }

    private func openFolder(_ index: Int, in hierarchy: ScanResult, anchor: UnitPoint = .center) {
        guard let current = model.overviewHierarchy, current.rootURL == hierarchy.rootURL,
              current.nodes.indices.contains(index), current.url(for: index) == hierarchy.url(for: index),
              current.nodes[index].identity == hierarchy.nodes[index].identity else { return }
        model.openOverviewFolder(index, anchor: anchor)
    }

    private func folderDetail(_ index: Int, in hierarchy: ScanResult) -> some View {
        let item = hierarchy.nodes[index]
        let url = hierarchy.url(for: index)
        let relativePath = url.pathComponents.dropFirst(hierarchy.rootURL.pathComponents.count).joined(separator: " / ")
        return VStack(alignment: .leading, spacing: 8) {
            Text(item.name).font(.system(size: 13, weight: .semibold))
                .lineLimit(1).truncationMode(.middle)
            Text(relativePath)
                .lineLimit(1).truncationMode(.middle)
                .help(relativePath)
            Text("\(formatBytes(item.allocated)) on disk · \(formatBytes(item.logical)) file size")
            if item.incomplete {
                Text("This folder includes entries the scan could not read.").foregroundStyle(.orange)
            }
            Button("Open Folder") { openFolder(index, in: hierarchy) }
                .disabled(item.identity == nil)
                .controlSize(.small)
                .accessibilityIdentifier("openSunburstFolder")
        }
        .font(.system(size: 11))
        .foregroundStyle(AtlasColor.secondary)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func detail(_ index: Int) -> some View {
        let item = result.nodes[index]
        let url = result.url(for: index)
        let appearance = FileAppearance(item, url: url)
        let candidate = model.candidate(index)
        let collected = candidate.map(model.isCollected) ?? false
        return VStack(alignment: .leading, spacing: 9) {
            if item.kind == .file, let identity = item.identity {
                Button {
                    if let current = liveItemIndex(index) { model.open(current) }
                } label: {
                    FileThumbnail(url: url, identity: identity, icon: appearance.icon, style: .inspector)
                        .id(url)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Preview " + item.name)
                .help("Open file preview")
            }
            Text(item.name).font(.system(size: 13, weight: .semibold))
                .lineLimit(1).truncationMode(.middle)
            Text(item.kind == .directory && (model.showingListing || (model.scanning && model.metric.value(item) == 0))
                 ? "Folder size pending"
                 : "\(formatBytes(item.allocated)) on disk · \(formatBytes(item.logical)) file size")
                .font(.system(size: 11))
                .foregroundStyle(AtlasColor.secondary)
            if item.incomplete {
                Text("This item includes entries the scan could not read.")
                    .font(.system(size: 11)).foregroundStyle(.orange)
            }
            HStack(spacing: 6) {
                if item.kind == .directory || item.kind == .file {
                    Button(item.kind == .directory ? "Open" : "Preview") { model.open(index) }
                        .disabled(item.identity == nil)
                        .accessibilityIdentifier("openSelected")
                }
                Button { model.reveal(index) } label: { Image(systemName: "arrow.up.forward.app") }
                    .disabled(item.identity == nil)
                    .accessibilityLabel("Reveal in Finder")
                    .help("Reveal in Finder")
                Spacer(minLength: 0)
                Button {
                    model.stage(index)
                } label: {
                    Label(collected ? "Collected" : "Collect", systemImage: collected ? "checkmark" : "tray.and.arrow.down")
                }
                .disabled(candidate == nil || collected)
                .accessibilityIdentifier("collectSelected")
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct WorkspaceStatusBar: View {
    let model: AtlasModel
    let result: ScanResult
    let active: ScanNode
    let display: ScanDisplay

    var body: some View {
        HStack(spacing: 8) {
            if model.scanning || model.finishingScan {
                ScanPulse(complete: model.finishingScan, estimate: model.estimatedScanFraction)
                    .id(model.scanID)
                    .frame(width: 112)
            } else {
                Image(systemName: active.incomplete ? "exclamationmark.circle"
                      : model.verified ? "checkmark.circle" : "clock")
                    .foregroundStyle(active.incomplete ? .orange : AtlasColor.gold)
            }
            if model.scanning {
                if !model.scanningCurrentFolder, let location = model.scanLocationTitle {
                    Text("Scanning \(location)…").lineLimit(1)
                }
                ScanReadout(progress: model.progress, remaining: model.estimatedBytesRemaining,
                            isLive: model.scanning)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .accessibilityIdentifier("scanStatus")
                if model.showingPreviousResult {
                    Image(systemName: "clock")
                        .help(status)
                        .accessibilityLabel(status)
                }
                Spacer()
                Button("Cancel Scan", action: model.cancel)
                    .buttonStyle(.borderless)
                    .keyboardShortcut(.cancelAction)
            } else {
                Text(status).lineLimit(1).accessibilityIdentifier("scanStatus")
                Spacer()
                if model.scanNeedsAccess {
                    Button("Review folder access") { model.showPermissions = true }
                        .buttonStyle(.borderless)
                } else if model.verified {
                    Text(display == .sunburst ? "Double-click a sector to open"
                         : model.showingOtherItems ? "Click to inspect · Double-click to open"
                         : "Hover to preview · Click to pin · Click again to open")
                        .lineLimit(1)
                }
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(AtlasColor.secondary)
        .frame(height: 20)
    }

    private var summary: String {
        "\(active.children.count.formatted()) items · \(formatBytes(model.metric.value(active)))"
    }

    private var status: String {
        if model.finishingScan {
            return active.incomplete ? "\(summary) · Incomplete" : "Updated · \(summary)"
        }
        if model.showingListing { return model.scanning ? "Measuring folder sizes…" : "Not measured · Rescan for folder sizes" }
        if model.showingPreviousResult, let last = model.lastScannedAt {
            let date = last.formatted(date: .abbreviated, time: .shortened)
            return model.scanning ? "Last scan · \(date)" : "Last scan · \(date) · Rescan to update"
        }
        if model.isAtRoot {
            let count = "\(result.files.formatted()) files · \(result.directories.formatted()) folders"
            if result.skipped > 0 { return "\(count) · \(result.skipped.formatted()) skipped" }
            let seconds = result.duration.formatted(.number.precision(.fractionLength(2)))
            return "\(count) · \(seconds)s"
        }
        return active.incomplete ? "Some entries could not be scanned" : "Scan complete"
    }
}

private struct WorkspaceOverviewHeader: View {
    let title: String
    @Bindable var model: AtlasModel
    let showStats: Bool
    let metricLabel: String
    let metricValue: String
    let itemCount: String
    let largest: ScanNode?
    let freeBytes: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                Text(verbatim: title)
                    .font(.system(size: 36, weight: .regular, design: .serif))
                    .tracking(-1.1)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("currentFolder")
                Picker("Size", selection: $model.metric) {
                    ForEach(SizeMetric.allCases, id: \.self) { metric in
                        Text(metric.rawValue).tag(metric)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 150)
                .accessibilityLabel("Size metric")
                .help("Allocated disk blocks or logical file size")
            }
            HStack(spacing: 12) {
                if let parent = model.backDestination {
                    Button(action: model.goUp) {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.backward")
                            Text("Back")
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(AtlasColor.gold)
                    }
                    .buttonStyle(AtlasButtonStyle())
                    .help("Back to " + parent.path + " (⌘↑)")
                    .accessibilityLabel("Back to " + model.label(parent))
                    .accessibilityIdentifier("parentFolder")
                }
                Spacer(minLength: 0)
                if showStats {
                    ZStack(alignment: .trailing) {
                        if let removal = model.pendingRemoval {
                            HStack(spacing: 10) {
                                Text("Remove \(removal.countText)")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(Color(rgb: 0xFF8A7D))
                                Text(removal.sizeLabel)
                                    .font(.system(size: 19, weight: .semibold))
                                    .foregroundStyle(AtlasColor.gold)
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("pendingRemovalSummary")
                            .transition(.asymmetric(
                                insertion: .offset(y: 12).combined(with: .opacity),
                                removal: .opacity
                            ))
                        } else {
                            HStack(spacing: 12) {
                                if model.scanningCurrentFolder && !model.showingListing && !model.showingPreviousResult {
                                    LiveScanNumber(text: metricValue, isLive: true, size: 19, weight: .semibold,
                                                   color: AtlasColor.goldNS)
                                        .help(metricLabel)
                                } else {
                                    Text(metricValue)
                                        .font(.system(size: 19, weight: .semibold))
                                        .foregroundStyle(AtlasColor.gold)
                                        .help(metricLabel)
                                }
                                Text(itemCount + (itemCount == "1" ? " item" : " items"))
                                if let freeBytes {
                                    Text(freeBytes + " free")
                                } else if let largest, model.isAtRoot {
                                    Text("Largest  " + formatBytes(model.metric.value(largest)))
                                        .help(largest.name)
                                }
                            }
                            .transition(.opacity)
                        }
                    }
                    .frame(height: 32, alignment: .trailing)
                    .clipped()
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.37), value: model.pendingRemoval)
                }
            }
            .lineLimit(1)
            .monospacedDigit()
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(AtlasColor.secondary)
            .frame(height: 32)
        }
    }
}

private struct WorkspaceInspectorHeader: View {
    let title: String
    let count: String
    @Binding var search: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title)
                    .font(.system(size: 23, weight: .regular, design: .serif))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Text(count)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(AtlasColor.secondary)
            }
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(AtlasColor.secondary)
                TextField("Filter this folder", text: $search)
                    .textFieldStyle(.plain)
                    .accessibilityIdentifier("itemFilter")
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear Filter")
                        .help("Clear Filter")
                }
            }
            .font(.system(size: 12))
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(AtlasColor.canvas, in: RoundedRectangle(cornerRadius: 7))
            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(AtlasColor.stroke) }
        }
        .padding(14)
    }
}

struct ItemActions: View {
    let model: AtlasModel
    let index: Int

    var body: some View {
        if let result = model.result, result.nodes.indices.contains(index) {
            let item = result.nodes[index]
            if item.kind == .directory || item.kind == .file {
                Button(item.kind == .directory ? "Open Folder" : "Preview") { model.open(index) }
                    .disabled(item.identity == nil)
            }
            Button("Reveal in Finder") { model.reveal(index) }.disabled(item.identity == nil)
            if let candidate = model.candidate(index) {
                Button("Add to Collection") { model.stage(index) }.disabled(model.isCollected(candidate))
            }
        }
    }
}

extension ScanNode {
    var icon: String {
        switch kind {
        case .directory: "folder"
        case .file: "doc"
        case .link: "link"
        case .unavailable: "exclamationmark.circle"
        }
    }
}
