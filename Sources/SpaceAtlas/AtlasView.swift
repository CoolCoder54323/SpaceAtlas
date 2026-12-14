import AppKit
import SwiftUI

enum AtlasColor {
    static let canvas = Color(rgb: 0x070F21)
    static let rail = Color(rgb: 0x11213B)
    static let panel = Color(rgb: 0x203858)
    static let stroke = Color.white.opacity(0.12)
    static let ivory = Color(rgb: 0xF3EDE1)
    static let secondary = Color(rgb: 0xB6C7DF)
    static let gold = Color(rgb: 0xFFD38A)

    static let amber = Color(rgb: 0xF2995E)
    static let sunlight = LinearGradient(colors: [Color(rgb: 0xFFF0BC), gold, Color(rgb: 0xFFAE6F)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing)

    static let canvasNS = nsColor(rgb: 0x070F21)
    static let railNS = nsColor(rgb: 0x11213B)
    static let panelNS = nsColor(rgb: 0x203858)
    static let ivoryNS = nsColor(rgb: 0xF3EDE1)
    static let secondaryNS = nsColor(rgb: 0xB6C7DF)
    static let goldNS = nsColor(rgb: 0xFFD38A)

    static func nsColor(rgb: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(
            srgbRed: Double((rgb >> 16) & 255) / 255,
            green: Double((rgb >> 8) & 255) / 255,
            blue: Double(rgb & 255) / 255,
            alpha: alpha
        )
    }
}

extension Color {
    init(rgb: UInt32) {
        self.init(red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }
}

struct AtlasView: View {
    @Bindable var model: AtlasModel
    @State private var browseAfterPicker = false
    @AppStorage("storageView") private var display: ScanDisplay = .treemap
    @State private var flightCoordinator = CollectionFlightCoordinator()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var opening: MapOpening?
    @State private var phase = 0.0

    private struct MapOpening {
        let scanID: UUID
        let sidebar: Bool
        let reading: DialReading
    }

    private static let sidebarWidth: CGFloat = 209

    private func sidebar(departing: Bool = false) -> some View {
        HStack(spacing: 0) {
            if model.tour.guidingMap && !departing {
                MapTourGuide(model: model).frame(width: 252)
            } else {
                AtlasSidebarView(model: model, departing: departing).frame(width: Self.sidebarWidth - 1)
            }
            Rectangle().fill(AtlasColor.stroke).frame(width: 1)
        }
    }

    private var pages: some View {
        HStack(spacing: 0) {
            if model.showsSidebar {
                sidebar()
                    .disabled(model.tour.step == .paused)
                    .opacity(model.tour.step == .paused ? 0.2 : 1)
                    .transition(reduceMotion ? .identity : .move(edge: .leading).combined(with: .opacity))
            }
            AtlasContentColumn(model: model, display: $display, openMap: openMap)
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.42), value: model.showsSidebar)
        // Lay out the live map at its final width before the iris opens.
        .transaction { if opening != nil { $0.disablesAnimations = true } }
        .overlay {
            if let opening {
                HStack(spacing: 0) {
                    if opening.sidebar { sidebar(departing: true) }
                    AtlasWelcome(model: model, openMap: { _ in }, sidebarVisible: opening.sidebar, departing: opening.reading)
                }
                .background(AtlasColor.canvas)
                .modifier(DialTransition(sidebarWidth: opening.sidebar ? Self.sidebarWidth : 0, phase: phase))
                .accessibilityHidden(true)
            }
        }
        .disabled(model.showCollection || model.tour.reviewing)
        .allowsHitTesting(!model.showCollection && !model.tour.reviewing && opening == nil)
        .accessibilityHidden(model.showCollection || model.tour.reviewing)
        .onChange(of: opening?.scanID) { _, id in
            if let id { animateOpening(id) }
        }
        .onChange(of: model.scanID) { if opening != nil { finishOpening() } }
        .onChange(of: reduceMotion) { if reduceMotion { finishOpening() } }
        .onChange(of: model.onOverview) { _, visible in
            if !visible && model.tour.holdsOverview { model.tour.interrupt() }
            if visible && model.tour.guidingMap { model.tour.interrupt() }
        }
        .onDisappear {
            finishOpening()
            model.tour.interrupt()
        }
    }

    var body: some View {
        pages.coordinateSpace(name: "atlasWindow")
        .disabled(model.tour.step == .report)
        .accessibilityHidden(model.tour.step == .report)
        .overlay {
            if model.tour.step == .report, let summary = model.tour.summary {
                TourReport(summary: summary, openPractice: model.tour.openPractice, finish: model.tour.finish)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.32), value: model.tour.step == .report)
        .onPreferenceChange(CollectionTargetRectKey.self) { rect in
            if rect != .zero { flightCoordinator.targetRect = rect }
        }
        .overlay {
            CollectionFlightOverlay(coordinator: flightCoordinator)
                .allowsHitTesting(false)
        }
        .environment(\.collectionFlight, flightCoordinator)
        .background {
            if model.showingMap {
                AtlasBackdrop(scene: .map, emphasis: 0.42)
            } else {
                AtlasColor.canvas
            }
        }
        .onChange(of: model.overviewIsBase) { _, home in
            if !home { model.overviewSidebarVisible = false }
        }
        .overlay {
            CollectionPresentation(model: model)
        }
        .ignoresSafeArea(.container, edges: .top)
        .foregroundStyle(AtlasColor.ivory)
        .tint(AtlasColor.gold)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshPermissionStatus(retryOnChange: true)
        }
        .sheet(isPresented: $model.showPicker, onDismiss: {
            if browseAfterPicker {
                browseAfterPicker = false
                model.browseFolder()
            }
        }) {
            ScanPicker(model: model) {
                browseAfterPicker = true
                model.showPicker = false
            }
        }
        .sheet(item: $model.preview) { item in FilePreview(item: item, model: model) }
        .alert(item: $model.notice) { notice in
            Alert(title: Text(notice.title), message: Text(notice.message), dismissButton: .default(Text("OK")))
        }
    }

    private func openMap(_ reading: DialReading) {
        guard opening == nil else { return }
        if !reduceMotion, model.blockedScanURL == nil, DialTransition.library != nil {
            opening = MapOpening(scanID: model.scanID, sidebar: model.overviewSidebarVisible, reading: reading)
        }
        display = .treemap
        model.inspectWelcomeScan()
        if opening == nil { model.tour.mapOpened() }
    }

    private func animateOpening(_ id: UUID) {
        withAnimation(.linear(duration: 0.76), completionCriteria: .removed) {
            phase = 1
        } completion: {
            guard opening?.scanID == id else { return }
            withAnimation(.linear(duration: 0.48), completionCriteria: .removed) {
                phase = 2
            } completion: {
                guard opening?.scanID == id else { return }
                finishOpening()
            }
        }
    }

    private func finishOpening() {
        opening = nil
        phase = 0
        model.tour.mapOpened()
    }
}

private struct AtlasContentColumn: View {
    let model: AtlasModel
    @Binding var display: ScanDisplay
    let openMap: (DialReading) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if model.showPermissions {
                PermissionsView(model: model)
            } else if model.showTrends {
                TrendsView(model: model)
            } else if model.onOverview {
                AtlasWelcome(model: model, openMap: openMap, sidebarVisible: model.showsSidebar)
                    .id(model.tour.generation)
                    .transition(.opacity)
            } else {
                VStack(spacing: 0) {
                    if model.tour.guidingMap {
                        TourMapHeader(model: model)
                    } else {
                        AtlasToolbarView(model: model, display: $display)
                    }
                    Divider().overlay(AtlasColor.stroke)
                    AtlasWorkspaceContainer(model: model, display: display)
                }
                .transition(.opacity)
            }
        }
        .allowsHitTesting(model.pendingLocationID == nil)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.31), value: model.overviewIsBase)
    }
}

private struct AtlasWorkspaceContainer: View {
    let model: AtlasModel
    let display: ScanDisplay

    var body: some View {
        ZStack {
            if let url = model.blockedScanURL {
                BlockedScanView(model: model, url: url)
            } else if model.awaitingFirstScan, model.result == nil, model.currentURL != nil {
                PrescanWorkspace(model: model)
            } else if let result = model.result, let scope = model.presentedURL ?? model.currentURL {
                ScanWorkspace(model: model, result: result, orderedItems: model.orderedItems,
                              selection: model.selection, scope: scope, display: display, completedRefresh: model.completedRefresh)
            } else if model.scanning {
                AtlasScanning(model: model)
            } else {
                PrescanWorkspace(model: model)
            }
        }
    }
}

private struct PrescanWorkspace: View {
    let model: AtlasModel

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "square.grid.3x3.middle.filled")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(AtlasColor.gold)
            VStack(spacing: 6) {
                Text(model.currentTitle)
                    .font(.system(size: 20, weight: .semibold))
                Text("This folder hasn’t been scanned yet")
                    .font(.system(size: 12))
                    .foregroundStyle(AtlasColor.secondary)
            }
            Button {
                model.startScan()
            } label: {
                Label("Start Scan", systemImage: "arrow.clockwise.circle.fill")
                    .padding(.horizontal, 18)
                    .padding(.vertical, 9)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("startScan")
            .help("Measure every item in this folder")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ZStack {
                AtlasColor.canvas.opacity(0.42)
                BlankTileCanvas()
            }
        }
    }
}

/// The empty tilemap a location shows before its first scan: a faint grid of
/// unmeasured squares waiting to be filled.
private struct BlankTileCanvas: View {
    var body: some View {
        Canvas { context, size in
            let side: CGFloat = 96
            let gap: CGFloat = 10
            let stride = side + gap
            let columns = max(1, Int(size.width / stride) + 1)
            let rows = max(1, Int(size.height / stride) + 1)
            for row in 0..<rows {
                for column in 0..<columns {
                    let rect = CGRect(x: CGFloat(column) * stride, y: CGFloat(row) * stride,
                                      width: side, height: side)
                    let path = Path(roundedRect: rect.insetBy(dx: 1, dy: 1), cornerRadius: 10)
                    context.stroke(path, with: .color(AtlasColor.stroke.opacity(0.55)), lineWidth: 1)
                }
            }
        }
        .allowsHitTesting(false)
    }
}

private struct AtlasSidebarView: View {
    private static let visibleVolumeLimit = 3

    let model: AtlasModel
    let departing: Bool
    @State private var showingAllVolumes = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var visibleVolumes: [Location] {
        Array(model.volumes.prefix(Self.visibleVolumeLimit))
    }

    private var extraVolumes: [Location] {
        Array(model.volumes.dropFirst(Self.visibleVolumeLimit))
    }

    private var selectedLocationID: URL? {
        if let pending = model.pendingLocationID { return pending }
        guard !departing, model.showingMap else { return nil }
        return model.target?.id
    }

    private var hasSelectedExtraVolume: Bool {
        guard let targetID = selectedLocationID else { return false }
        return extraVolumes.contains { $0.id == targetID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                model.cancelLocationSelection()
                model.showPermissions = false
                model.showTrends = false
                model.overviewSidebarVisible = false
                model.showingWelcome = true
            } label: {
                HStack(spacing: 9) {
                    AtlasLogo()
                        .frame(width: 29, height: 29)
                        .foregroundStyle(AtlasColor.gold)
                    Text("Space Atlas")
                        .font(.system(size: 24, design: .serif))
                        .tracking(-0.65)
                }
                .padding(7)
            }
            .buttonStyle(AtlasRowStyle())
            .help("Storage overview")
            .accessibilityLabel("Space Atlas overview")
            .padding(.horizontal, 10)
            .atlasHeader()
            .padding(.bottom, 6)

            Button(action: model.chooseFolder) {
                HStack {
                    Label("New Scan", systemImage: "plus")
                    Spacer()
                    Text("⌘O").foregroundStyle(AtlasColor.secondary)
                }
            }
            .buttonStyle(AtlasButtonStyle())
            .padding(.horizontal, 13)
            .padding(.bottom, 22)
            .accessibilityIdentifier("newScan")

            if departing {
                // Native scroll views cannot be sampled by a SwiftUI layer shader.
                GeometryReader { _ in locationRows }.clipped()
            } else {
                ScrollViewReader { scrollProxy in
                    ScrollView {
                        locationRows
                    }
                    .onChange(of: showingAllVolumes) { _, expanded in
                        guard expanded else { return }
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(60))
                            guard showingAllVolumes else { return }
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.34)) {
                                if hasSelectedExtraVolume, let targetID = selectedLocationID {
                                    scrollProxy.scrollTo(targetID, anchor: .center)
                                } else if extraVolumes.count <= 3, let lastID = extraVolumes.last?.id {
                                    scrollProxy.scrollTo(lastID, anchor: .bottom)
                                } else {
                                    scrollProxy.scrollTo("toggleMoreVolumes", anchor: .top)
                                }
                            }
                        }
                    }
                }
            }
            Divider().overlay(AtlasColor.stroke)
            HStack(spacing: 2) {
                panelLink(.trends, title: "Trends", icon: "chart.line.uptrend.xyaxis",
                          selected: model.showTrends, identifier: "openTrends")
                panelLink(.permissions, title: "Access", icon: "lock.shield",
                          selected: model.showPermissions, identifier: "openPermissions")
            }
            .padding(.horizontal, 10)
            .padding(.top, 10)
            CollectionTray(model: model)
                .padding(.horizontal, 12)
                .padding(.top, 16)
                .padding(.bottom, 14)
        }
        .background {
            LinearGradient(colors: [AtlasColor.rail.opacity(0.90), AtlasColor.canvas.opacity(0.88)],
                           startPoint: .top, endPoint: .bottom)
            AtlasGrain().opacity(0.45)
        }
        .onAppear {
            if hasSelectedExtraVolume { showingAllVolumes = true }
        }
        .onChange(of: selectedLocationID) { _, newID in
            if let newID, extraVolumes.contains(where: { $0.id == newID }), !showingAllVolumes {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.27)) {
                    showingAllVolumes = true
                }
            }
        }
        .onChange(of: extraVolumes.isEmpty) { _, isEmpty in
            if isEmpty {
                showingAllVolumes = false
            } else if hasSelectedExtraVolume {
                showingAllVolumes = true
            }
        }
    }

    private func panelLink(_ panel: AtlasModel.Panel, title: String, icon: String, selected: Bool,
                           identifier: String) -> some View {
        let active = selected && model.pendingLocationID == nil
        let needsAttention = panel == .permissions && (!model.permissions.paused.isEmpty || !model.permissions.unavailable.isEmpty)
        return Button { model.openPanel(panel) } label: {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 16)).frame(height: 19)
                    .foregroundStyle(active ? AtlasColor.gold : AtlasColor.secondary)
                    .overlay(alignment: .topTrailing) {
                        if needsAttention {
                            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(AtlasColor.gold)
                                .offset(x: 9, y: -4)
                        }
                    }
                Text(title).font(.system(size: 11, weight: .medium))
            }
            .frame(maxWidth: .infinity).padding(.vertical, 8)
        }
        .buttonStyle(AtlasRowStyle(selected: active))
        .accessibilityLabel(panel == .permissions ? "Folder Access" : title)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityValue(needsAttention ? "Saved folders need attention" : "")
        .accessibilityIdentifier(identifier)
    }

    private var locationRows: some View {
        VStack(alignment: .leading, spacing: 20) {
            if let target = model.target, !model.volumes.contains(where: { $0.id == target.id }),
               !model.places.contains(where: { $0.id == target.id }) {
                locationGroup("Open folder", locations: [target])
            }
            locationGroup("Folders", locations: model.places)
            volumeGroup
        }
        .padding(.horizontal, 11)
        .padding(.bottom, 12)
    }

    @ViewBuilder
    private func locationGroup(_ title: String, locations: [Location]) -> some View {
        if !locations.isEmpty {
            locationSection(title) {
                ForEach(locations) { location in
                    locationRow(location)
                }
            }
        }
    }

    @ViewBuilder
    private var volumeGroup: some View {
        if !model.volumes.isEmpty {
            locationSection("Drives") {
                ForEach(visibleVolumes) { location in
                    locationRow(location)
                }
                if !extraVolumes.isEmpty {
                    volumeDropdownButton
                        .id("toggleMoreVolumes")
                    if showingAllVolumes {
                        ForEach(extraVolumes) { location in
                            locationRow(location)
                                .id(location.id)
                                .transition(.opacity)
                        }
                    }
                }
            }
        }
    }

    private func locationSection(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased()).tracking(1.6)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(AtlasColor.secondary)
                .padding(.leading, 9)
                .padding(.bottom, 4)
            content()
        }
    }

    private var volumeDropdownButton: some View {
        let highlighted = !showingAllVolumes && hasSelectedExtraVolume
        let count = extraVolumes.count
        return Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                showingAllVolumes.toggle()
            }
        } label: {
            HStack(spacing: 5) {
                Text(showingAllVolumes ? "Show less" : "\(count) more")
                    .contentTransition(.identity)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .rotationEffect(.degrees(showingAllVolumes ? 180 : 0))
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(highlighted ? AtlasColor.gold : AtlasColor.secondary)
            .padding(.vertical, 5)
            .padding(.horizontal, 9)
        }
        .buttonStyle(AtlasRowStyle(selected: highlighted))
        .accessibilityIdentifier("toggleMoreVolumes")
        .accessibilityLabel(showingAllVolumes ? "Hide additional drives" : "Show \(count) more \(count == 1 ? "drive" : "drives")")
        .accessibilityValue(showingAllVolumes ? "Expanded" : "Collapsed")
        .help(showingAllVolumes ? "Hide additional drives" : "Show \(count) more \(count == 1 ? "drive" : "drives")")
    }

    private func locationRow(_ location: Location) -> some View {
        let selected = selectedLocationID == location.id
        let usage = model.target?.id == location.id ? model.volumeUsage ?? location.usage : location.usage
        return Button { model.selectLocation(location) } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 9) {
                    Image(systemName: location.icon)
                        .frame(width: 17)
                        .foregroundStyle(selected ? AtlasColor.gold : AtlasColor.secondary)
                    Text(location.title).lineLimit(1)
                }
                .font(.system(size: 13, weight: .medium))
                if let usage {
                    GeometryReader { geometry in
                        Capsule().fill(.white.opacity(0.11))
                            .overlay(alignment: .leading) {
                                Capsule()
                                    .fill(AtlasColor.sunlight)
                                    .frame(width: geometry.size.width * Double(usage.used) / Double(usage.capacity))
                            }
                    }
                    .frame(height: 4)
                    .accessibilityHidden(true)
                    Text("\(formatBytes(usage.free)) available")
                        .font(.system(size: 10))
                        .foregroundStyle(AtlasColor.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
            .padding(.horizontal, 9)
        }
        .buttonStyle(AtlasRowStyle(selected: selected))
        .accessibilityLabel("Scan \(location.title)")
        .accessibilityValue(usage.map { "\(formatBytes($0.free)) available" } ?? "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help("Scan \(location.url.path)")
    }
}

private struct AtlasToolbarView: View {
    let model: AtlasModel
    @Binding var display: ScanDisplay

    var body: some View {
        HStack(spacing: 13) {
            AtlasBreadcrumbsBar(model: model)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 3) {
                ForEach(ScanDisplay.allCases, id: \.self) { view in
                    Button { display = view } label: {
                        Label(view.rawValue, systemImage: view == .treemap ? "rectangle.3.group" : "chart.pie")
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 10)
                            .frame(height: 27)
                            .foregroundStyle(display == view ? AtlasColor.gold : AtlasColor.secondary)
                    }
                    .buttonStyle(AtlasRowStyle(selected: display == view))
                    .accessibilityAddTraits(display == view ? .isSelected : [])
                }
            }
            .padding(3)
            .background(.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 9))
            .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(AtlasColor.stroke) }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Storage view")
            .accessibilityIdentifier("storageView")
            Button(action: model.rescan) {
                Image(systemName: "arrow.clockwise").frame(width: 13)
            }
            .buttonStyle(AtlasButtonStyle())
            .disabled(model.scanning)
            .help("Rescan (⌘R)")
            .accessibilityLabel("Rescan")
            Button(action: model.fullRescan) {
                Label("Full Refresh", systemImage: "arrow.triangle.2.circlepath")
            }
            .buttonStyle(AtlasButtonStyle(prominent: true))
            .disabled(model.scanning)
            .accessibilityIdentifier("fullRescan")
            .help("Measure \(model.currentTitle) from scratch and rebuild the map (⇧⌘R)")
        }
        .padding(.horizontal, 22)
        .atlasHeader()
        .background {
            LinearGradient(colors: [AtlasColor.rail.opacity(0.90), AtlasColor.canvas.opacity(0.74)],
                           startPoint: .leading, endPoint: .trailing)
            AtlasGrain().opacity(0.45)
        }
    }
}

struct AtlasRowStyle: ButtonStyle {
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        Row(label: configuration.label, selected: selected, pressed: configuration.isPressed)
    }

    private struct Row<Label: View>: View {
        let label: Label
        let selected: Bool
        let pressed: Bool
        @State private var hovered = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.isFocused) private var focused

        var body: some View {
            label
                .background {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(selected ? AtlasColor.gold.opacity(0.16) : .white.opacity(hovered || pressed ? 0.09 : 0))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(AtlasColor.gold.opacity(focused ? 0.8 : 0))
                }
                .contentShape(Rectangle())
                .onHover { hovered = $0 }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.20), value: hovered)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: selected)
        }
    }
}

private struct AtlasBreadcrumbsBar: View {
    let model: AtlasModel

    var body: some View {
        let path = model.breadcrumbs
        ViewThatFits(in: .horizontal) {
            trail(path, keep: path.count).fixedSize()
            if path.count > 3 { trail(path, keep: 3).fixedSize() }
            if path.count > 2 { trail(path, keep: 2).fixedSize() }
            trail(path, keep: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Folder path, \(model.metric.rawValue)")
    }

    private func trail(_ path: [URL], keep: Int) -> some View {
        let hidden = path.dropLast(min(keep, path.count))
        return HStack(spacing: 8) {
            if !hidden.isEmpty {
                Menu {
                    ForEach(hidden.reversed(), id: \.self) { url in
                        Button { model.go(to: url) } label: {
                            Text(verbatim: model.label(url) + (model.breadcrumbSize(url).map { "  ·  " + $0 } ?? ""))
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.system(size: 16))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Earlier folders")
                .help("Show earlier folders")
            }
            ForEach(path.suffix(keep), id: \.self) { url in
                if url != path.first {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(AtlasColor.secondary.opacity(0.7))
                        .accessibilityHidden(true)
                }
                if url == path.last {
                    segment(url, current: true)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(AtlasColor.gold.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
                } else {
                    Button { model.go(to: url) } label: {
                        segment(url, current: false).padding(.vertical, 5).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .lineLimit(1)
    }

    private func segment(_ url: URL, current: Bool) -> some View {
        let size = model.breadcrumbSize(url)
        return HStack(spacing: 7) {
            Image(systemName: url == model.target?.url ? model.target?.icon ?? "folder" : "folder.fill")
                .foregroundStyle(current ? AtlasColor.gold : AtlasColor.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: model.label(url))
                    .font(.system(size: 13, weight: .semibold))
                    .truncationMode(.middle)

                if let size {
                    LiveScanNumber(text: size, isLive: current && model.scanningCurrentFolder
                                   && !model.showingPreviousResult, size: 11, weight: .regular,
                                   color: current ? AtlasColor.goldNS : AtlasColor.secondaryNS)
                }
            }
        }
        .help(url.path + (size.map { "  ·  " + $0 + " " + model.metric.rawValue } ?? ""))
        .accessibilityElement(children: .combine)
    }
}
