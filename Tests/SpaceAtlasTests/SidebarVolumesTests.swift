import AppKit
import AtlasCore
import SwiftUI
import Testing
@testable import SpaceAtlas

@Suite(.serialized)
@MainActor
struct SidebarVolumesTests {
    private static let hostWindow: NSWindow = {
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 1000, height: 700),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        return window
    }()

    private static func makeModel(volumeCount: Int) -> (AtlasModel, [Location]) {
        let model = AtlasModel()
        model.overviewSidebarVisible = true
        let places = [
            Location(title: "Home", url: URL(filePath: "/Users/test"), icon: "house", usage: nil),
            Location(title: "Downloads", url: URL(filePath: "/Users/test/Downloads"), icon: "arrow.down.circle", usage: nil),
            Location(title: "Applications", url: URL(filePath: "/Applications"), icon: "square.grid.2x2", usage: nil),
        ]
        let volumes = (1...volumeCount).map { index in
            Location(
                title: index == 1 ? "Macintosh HD" : "Drive \(index)",
                url: URL(filePath: index == 1 ? "/System/Volumes/Data" : "/Volumes/Drive-\(index)", directoryHint: .isDirectory),
                icon: index == 1 ? "internaldrive" : "externaldrive",
                usage: nil
            )
        }
        model.places = places
        model.volumes = volumes
        model.locationLoader = { (places, volumes) }
        return (model, volumes)
    }

    @Test func dialColorTracksUsageIndependentlyOfScanProgress() {
        #expect(DialPalette.forUsage(0.3999, scanning: false) == .lightGreen)
        #expect(DialPalette.forUsage(0.40, scanning: false) == .gold)
        #expect(DialPalette.forUsage(0.8999, scanning: false) == .gold)
        #expect(DialPalette.forUsage(0.90, scanning: false) == .coral)
        #expect(DialPalette.forUsage(1, scanning: false) == .coral)
        #expect(DialPalette.forUsage(0.95, scanning: true) == .gold)
    }

    @Test func dialTransitionShaderLoads() async throws {
        try #require(DialTransition.library != nil)
        if #available(macOS 15, *) {
            try await DialTransition.shader(anchor: CGPoint(x: 0.70, y: 0.43), phase: 0.5).compile(as: .layerEffect)
        }
    }

    @Test func dialStaysCenteredOverThePaintedSpiral() {
        for size in [CGSize(width: 781, height: 650), CGSize(width: 990, height: 650),
                     CGSize(width: 1260, height: 790), CGSize(width: 1920, height: 800),
                     CGSize(width: 1000, height: 1150)] {
            let layout = WelcomeLayout(size: size)
            #expect((0.65...0.73).contains(layout.center.x / size.width))
            #expect((0.40...0.46).contains(layout.center.y / size.height))
            let sky = layout.sky
            #expect(sky.insetBy(dx: -0.001, dy: -0.001).contains(CGRect(origin: .zero, size: size)))
            #expect(abs(sky.minX + 1084 * sky.width / 1536 - layout.center.x) < 0.001)
            #expect(abs(sky.minY + 450 * sky.height / 1024 - layout.center.y) < 0.001)
            #expect(layout.diameter * DialGeometry.scale(0) < 32)
            #expect(DialGeometry.scale(1) == 1)
        }
    }

    private func overviewButtons(in view: NSView) -> [NSRect] {
        if String(describing: type(of: view)).contains("FocusRingView") {
            return [view.convert(view.bounds, to: nil)]
        }
        return view.subviews.flatMap { overviewButtons(in: $0) }
    }

    @Test func diskAccessOnlyAppearsWhenStartingAGuidedScan() async throws {
        let tour = FirstScanTour(replay: true)
        tour.launched()
        @MainActor final class Grant { var enabled = false }
        let grant = Grant()
        let model = AtlasModel(permissions: FolderPermissions(fullDiskAccessProbe: { grant.enabled }), tour: tour)
        let root = URL.temporaryDirectory
        let usage = try #require(VolumeUsage(url: root))
        let drive = Location(title: "Test Drive", url: root, icon: "internaldrive", usage: usage)
        model.volumes = [drive]
        model.locationLoader = { ([], [drive]) }
        model.hasPresentedIntro = true
        var requested: URL?
        let window = Self.hostWindow
        let host = NSHostingView(rootView: AtlasWelcome(model: model, openMap: { _ in }, openSettings: {
            requested = $0
            return true
        }))
        window.contentView = host
        defer { window.contentView = nil }
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(240))
        func choices() -> [NSRect] {
            overviewButtons(in: host).filter { $0.width > 110 && $0.height < 52 }.sorted { $0.midX < $1.midX }
        }
        #expect(choices().isEmpty)
        let dial = WelcomeLayout(size: host.bounds.size)
        try await clickSwiftUIButton(rectInWindow: host.convert(CGRect(origin: dial.center, size: .zero), to: nil), in: window)
        try await Task.sleep(for: .milliseconds(320))
        #expect(!model.scanning && requested == nil)
        try #require(choices().count == 2)
        try await clickSwiftUIButton(rectInWindow: try #require(choices().last), in: window)
        #expect(requested == fullDiskAccessSettingsURL && !model.scanning)
        grant.enabled = true
        model.refreshPermissionStatus()
        #expect(await waitUntil { choices().count < 2 && model.permissions.hasFullDiskAccess })
        #expect(tour.step == .ready && !model.scanning)
    }

    // Use the live opener directly so this integration check doesn't depend on
    // synthetic events reaching a background test window.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPACE_ATLAS_TEST_SETTINGS"] == "1"))
    func fullDiskAccessOpensSystemSettingsWithoutCrashing() async throws {
        let overview = AtlasWelcome(model: AtlasModel(), openMap: { _ in })
        try #require(overview.openSettings(fullDiskAccessSettingsURL))
        #expect(await waitUntil {
            NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.systempreferences"
        })
        try await Task.sleep(for: .seconds(1))
    }

    @Test func overviewActionsWorkBeforeVolumesLoad() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(Location.home.url == FileManager.default.homeDirectoryForCurrentUser)
        let home = Location(title: "Home", url: root, icon: "house", usage: nil)
        let model = AtlasModel(cacheDirectory: root.appending(path: "cache"))
        model.locationLoader = { ([], []) }
        model.hasPresentedIntro = true
        let window = Self.hostWindow
        let host = NSHostingView(rootView: AtlasWelcome(model: model, openMap: { _ in }, home: home))
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
        window.orderBack(nil)
        defer { model.cancel(); window.contentView = nil }
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(350))

        let controls = overviewButtons(in: host)
        let links = controls.filter { $0.height > 55 }.sorted { $0.midX < $1.midX }
        try #require(links.count == 3)
        try await clickSwiftUIButton(rectInWindow: links[0], in: window)
        #expect(model.showPermissions && !model.showTrends)
        try await clickSwiftUIButton(rectInWindow: links[1], in: window)
        #expect(model.showTrends && !model.showPermissions)
        try await clickSwiftUIButton(rectInWindow: links[2], in: window)
        #expect(model.target == home && model.showingMap)
    }

    @Test func overviewDialStartsOnceThenOpensTheLiveTreemap() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let directory = root.appending(path: "Test Drive", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["Archive", "Desktop", "Notes"] {
            try Data(repeating: 1, count: 65536).write(to: directory.appending(path: name))
        }
        let model = AtlasModel(cacheDirectory: root.appending(path: "cache"))
        let usage: VolumeUsage = try #require(VolumeUsage(url: directory))
        let drive = Location(title: "Test Drive", url: directory, icon: "internaldrive", usage: usage)
        model.volumes = [drive]
        model.locationLoader = { ([], [drive]) }
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish(); model.cancel() }
        model.beforeScanCompletion = { for await _ in gate.stream { break } }
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(ScanDisplay.sunburst.rawValue, forKey: "storageView")
        model.hasPresentedIntro = true
        let window = Self.hostWindow
        let host = NSHostingView(rootView: AtlasView(model: model).defaultAppStorage(defaults))
        window.contentView = host
        defer { window.contentView = nil }
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(130))
        #expect(model.onOverview && !model.showsSidebar)
        #expect(sidebarRowRects(in: host).isEmpty)
        let layout = WelcomeLayout(size: host.bounds.size)
        let rect = host.convert(CGRect(origin: layout.center, size: .zero), to: nil)
        try await clickSwiftUIButton(rectInWindow: rect, in: window)
        try #require(model.scanning)
        let id = model.scanID
        let reading = DialReading(model: model, drive: drive)
        #expect(model.dialShowsScan(drive) && model.onOverview && !model.showsSidebar)
        #expect(model.refreshingURL == nil)
        // Press the glowing live-map label below the dial center.
        let label = CGPoint(x: layout.center.x, y: layout.center.y + layout.diameter * 0.235)
        try await clickSwiftUIButton(rectInWindow: host.convert(CGRect(origin: label, size: .zero), to: nil), in: window)
        #expect(model.scanID == id && model.scanning)
        #expect(!model.onOverview && model.showsSidebar)
        #expect(defaults.string(forKey: "storageView") == ScanDisplay.treemap.rawValue)
        gate.continuation.finish()
        #expect(await waitUntil { !model.scanning && model.orderedItems.count == 3 })
        #expect(model.scanID == id && model.completedRefresh == nil)
        #expect(reading.live && !DialReading(model: model, drive: drive).live)
    }

    @Test func sidebarHidesDropdownWhenThreeOrFewerVolumes() async throws {
        let (model, _) = Self.makeModel(volumeCount: 3)
        let host = NSHostingView(rootView: AtlasView(model: model))
        Self.hostWindow.contentView = host
        Self.hostWindow.layoutIfNeeded()

        // 3 places + 3 volumes = 6 FocusRingViews inside the sidebar scroll view.
        #expect(await waitUntil { sidebarRowRects(in: host).count == 6 })
    }

    @Test func sidebarShowsOnlyTopThreeVolumesBehindCleanDropdown() async throws {
        let (model, _) = Self.makeModel(volumeCount: 6)
        let host = NSHostingView(rootView: AtlasView(model: model))
        Self.hostWindow.contentView = host
        Self.hostWindow.layoutIfNeeded()

        // 3 places + 3 visible volumes + 1 dropdown toggle = 7 FocusRingViews initially.
        #expect(await waitUntil { sidebarRowRects(in: host).count == 7 })

        let toggleRect = try #require(sidebarRowRects(in: host).last)
        let volumeRect = try #require(sidebarRowRects(in: host).first)
        #expect(toggleRect.width < volumeRect.width * 0.7)

        try await clickSwiftUIButton(rectInWindow: toggleRect, in: Self.hostWindow)

        // Expanded: 3 places + 3 top volumes + 1 toggle + 3 extra volumes = 10 FocusRingViews.
        #expect(await waitUntil { sidebarRowRects(in: host).count == 10 })

        // Re-query the toggle rect after expansion (since ScrollViewReader may scroll it into view).
        let expandedToggleRect = try #require(sidebarRowRects(in: host).first { $0.width < volumeRect.width * 0.7 })
        try await clickSwiftUIButton(rectInWindow: expandedToggleRect, in: Self.hostWindow)
        #expect(await waitUntil { sidebarRowRects(in: host).count == 7 })
    }

    @Test func selectingHiddenVolumeAutoExpandsDropdown() async throws {
        let root = URL.temporaryDirectory.appending(path: "SidebarVolume-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let (model, initialVolumes) = Self.makeModel(volumeCount: 4)
        let hiddenVolume = Location(title: "Hidden Drive", url: root, icon: "externaldrive", usage: nil)
        let places = model.places
        let volumes = initialVolumes + [hiddenVolume]
        model.volumes = volumes
        model.locationLoader = { (places, volumes) }

        let host = NSHostingView(rootView: AtlasView(model: model))
        Self.hostWindow.contentView = host
        Self.hostWindow.layoutIfNeeded()

        // 3 places + 3 visible volumes + 1 toggle = 7 FocusRingViews initially.
        #expect(await waitUntil { sidebarRowRects(in: host).count == 7 })

        model.start(hiddenVolume)
        defer { model.cancel() }

        // Auto-expanded: 3 places + 3 top + 1 toggle + 2 extra = 9 FocusRingViews.
        #expect(await waitUntil { sidebarRowRects(in: host).count == 9 })
    }
}

@MainActor
private func sidebarRowRects(in host: NSView) -> [NSRect] {
    func findScrollView(_ view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView, scroll.frame.width < 250 { return scroll }
        for subview in view.subviews {
            if let match = findScrollView(subview) { return match }
        }
        return nil
    }
    guard let scroll = findScrollView(host) else { return [] }
    var rects: [NSRect] = []
    func collect(_ view: NSView) {
        if String(describing: type(of: view)).contains("FocusRingView") {
            rects.append(view.convert(view.bounds, to: nil))
        }
        for subview in view.subviews { collect(subview) }
    }
    collect(scroll)
    return rects.sorted { $0.midY > $1.midY }
}

@MainActor
private func clickSwiftUIButton(rectInWindow: NSRect, in window: NSWindow) async throws {
    let point = NSPoint(x: rectInWindow.midX, y: rectInWindow.midY)
    let down = try #require(NSEvent.mouseEvent(
        with: .leftMouseDown,
        location: point,
        modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber,
        context: nil,
        eventNumber: 1,
        clickCount: 1,
        pressure: 1
    ))
    let up = try #require(NSEvent.mouseEvent(
        with: .leftMouseUp,
        location: point,
        modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime + 0.01,
        windowNumber: window.windowNumber,
        context: nil,
        eventNumber: 2,
        clickCount: 1,
        pressure: 0
    ))
    window.sendEvent(down)
    window.sendEvent(up)
    try await Task.sleep(for: .milliseconds(50))
}

@MainActor
private func waitUntil(timeout: Duration = .seconds(3), _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while !condition(), ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
}
