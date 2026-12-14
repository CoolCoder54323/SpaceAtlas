import AppKit
import AtlasCore
import SwiftUI
import Testing
@testable import SpaceAtlas

@MainActor @Test func tourPausesOnceAndOnlyResumesAfterOpeningFolder() async throws {
    let tour = FirstScanTour(replay: true)
    tour.launched()
    let checkpoint = try #require(tour.begin(id: UUID(), estimate: 1_000))
    try await checkpoint(149)
    #expect(tour.step == .measuring)
    var continued = false
    let worker = Task {
        try await checkpoint(150)
        continued = true
        try await checkpoint(200)
    }
    defer { worker.cancel() }
    try await waitUntil { tour.step == .paused }
    tour.openingMap()
    try await Task.sleep(for: .milliseconds(35))
    #expect(!continued)
    tour.mapOpened()
    tour.targetFolder("Pictures")
    try await Task.sleep(for: .milliseconds(35))
    #expect(!continued && tour.step == .live)
    tour.pinFolder()
    try await Task.sleep(for: .milliseconds(35))
    #expect(!continued && tour.step == .pinned)
    tour.navigated(isAtRoot: false)
    try await worker.value
    #expect(continued && tour.step == .inside)
}

@MainActor @Test func interruptedTourReleasesWorkerAndIgnoresOldResults() async throws {
    let tour = FirstScanTour(replay: true)
    tour.launched()
    let id = UUID()
    let checkpoint = try #require(tour.begin(id: id, estimate: nil))
    let worker = Task { try await checkpoint(512) }
    defer { worker.cancel() }
    try await waitUntil { tour.step == .paused }
    tour.interrupt()
    try await worker.value
    #expect(tour.step == .ready)
    _ = try #require(tour.begin(id: UUID(), estimate: 1_000))
    try await checkpoint(900)
    tour.measured(TourSummary(title: "Stale", bytes: 0, files: 0, folders: 0, skipped: 0,
                              largestFiles: [], leaders: []), id: id)
    #expect(tour.step == .measuring && tour.summary == nil)
}

@MainActor @Test func emptyTourScanCanContinueToResultsWithoutATile() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let empty = root.appending(path: "Empty", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let tour = FirstScanTour(replay: true)
    let model = AtlasModel(cacheDirectory: root.appending(path: "cache"),
                           trendStore: FolderTrendStore(directory: root), tour: tour)
    defer { model.cancel() }
    tour.launched()
    model.start(Location(title: "Empty", url: empty, icon: "folder", usage: nil), fromOverview: true)
    try await waitUntil { tour.step == .paused }
    model.inspectWelcomeScan()
    tour.mapOpened()
    #expect(tour.isScanPaused && model.orderedItems.isEmpty && tour.folderName == nil)
    tour.showResults()
    try await waitUntil { !model.scanning && tour.step == .report }
    #expect(tour.summary?.files == 0 && tour.summary?.leaders.isEmpty == true)
}

@MainActor @Test func pinnedTourCanSkipOrCancelWithoutOpeningFolder() async throws {
    for action in ["results", "skip", "cancel"] {
        let tour = FirstScanTour(replay: true)
        tour.launched()
        let checkpoint = try #require(tour.begin(id: UUID(), estimate: nil))
        var done = false
        let worker = Task {
            defer { done = true }
            try await checkpoint(512)
        }
        defer { worker.cancel() }
        try await waitUntil { tour.step == .paused }
        tour.openingMap()
        tour.mapOpened()
        tour.targetFolder("Pictures")
        tour.pinFolder()
        switch action {
        case "results": tour.showResults()
        case "skip": tour.finish()
        default: worker.cancel()
        }
        try await waitUntil { done }
        if action == "cancel" {
            await #expect(throws: CancellationError.self) { try await worker.value }
            tour.interrupt()
        } else {
            try await worker.value
        }
        #expect(!tour.isScanPaused)
    }
}

@MainActor @Test func firstScanTourOnRealDial() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let tour = FirstScanTour(defaults: defaults)
    #expect(tour.step == .launch)
    tour.launched()
    let root = URL.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    let driveURL = root.appending(path: "Studio", directoryHint: .isDirectory)
    for (folder, file, kb) in [("Renders", "Sunrise.mov", 4500), ("Pictures", "Orion.tiff", 2000),
                              ("Projects", "Atlas.zip", 1200), ("Sounds", "Launch.wav", 625),
                              ("Documents", "Notes.pdf", 384), ("Downloads", "Stars.jpg", 280)] {
        let url = driveURL.appending(path: folder, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data(repeating: 7, count: kb * 1024).write(to: url.appending(path: file))
    }
    let usage: VolumeUsage = try #require(VolumeUsage(url: driveURL))
    let drive = Location(title: "Studio", url: driveURL, icon: "internaldrive", usage: usage)
    let model = AtlasModel(cacheDirectory: root.appending(path: "cache"),
                           permissions: FolderPermissions(defaults: defaults, fullDiskAccessProbe: { false }), tour: tour)
    let saved = root.appending(path: "Keep.txt")
    try Data("My original collection".utf8).write(to: saved)
    let outside = try DiskScanner.listFolder(root)
    let keepIndex = try #require(outside.nodes.firstIndex { $0.name == "Keep.txt" })
    let keep = try #require(TrashItem(scan: outside, index: keepIndex))
    model.collection = [keep]
    model.volumes = [drive]
    model.locationLoader = { ([], [drive]) }
    model.hasPresentedIntro = true
    let host = NSHostingView(rootView: AtlasView(model: model).defaultAppStorage(defaults)
        .frame(width: 990, height: 650).environment(\.colorScheme, .dark))
    let window = tourWindow(host)
    defer { model.cancel(); window.contentView = nil; window.close() }
    try await Task.sleep(for: .milliseconds(250))
    let layout = WelcomeLayout(size: host.bounds.size)
    func press(_ point: CGPoint) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(with: type, location: host.convert(point, to: nil),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
            window.sendEvent(event)
        }
    }
    func buttons(_ view: NSView) -> [CGRect] {
        if String(describing: type(of: view)).contains("FocusRingView") {
            return [view.convert(view.bounds, to: host)]
        }
        return view.subviews.flatMap { buttons($0) }
    }
    func click(_ description: String, _ matches: (CGRect) -> Bool) async throws {
        try await Task.sleep(for: .milliseconds(450))
        let controls = buttons(host)
        let match = controls.first(where: matches)
        let button = try #require(match, "\(description) not found among \(controls)")
        try press(CGPoint(x: button.midX, y: button.midY))
        try await Task.sleep(for: .milliseconds(120))
    }
    try await snapshot(host, "ready", after: 240)
    try press(CGPoint(x: 180, y: 570))
    #expect(!model.scanning)
    try press(layout.center)
    try await snapshot(host, "access", after: 350)
    #expect(!model.scanning)
    try await click("Scan without access") { $0.width > 100 && $0.height < 48 && $0.midX < 495 && $0.midY > 325 }
    try await waitUntil { tour.step == .paused }
    #expect(model.scanning && model.onOverview)
    #expect(DialReading(model: model, drive: drive).estimate == 0.15)
    try await snapshot(host, "paused", after: 1100)
    try await Task.sleep(for: .milliseconds(400))
    try press(CGPoint(x: layout.center.x, y: layout.center.y + 0.235 * layout.diameter))
    try await waitUntil { tour.step == .live && tour.folderName == "Renders" }
    let rootBytes = try #require(model.result?.nodes.first?.allocated)
    let progress = model.progress?.bytes
    func targetRect() throws -> CGRect {
        try #require(buttons(host).first { $0.width > 250 && $0.height > 200 })
    }
    let target = try targetRect()
    let point = CGPoint(x: target.midX, y: target.midY)
    let map = try #require(treemapStage(in: host))
    #expect(map.contentContainer.sublayers?.contains { $0.animation(forKey: "treemap.entrance") != nil } == false)
    try await snapshot(host, "live", after: 600)
    try press(CGPoint(x: 875, y: 182))
    #expect(tour.step == .live && model.selection == nil)
    try await Task.sleep(for: .milliseconds(450))
    #expect(model.scanning && tour.summary == nil && model.progress?.bytes == progress)
    #expect(try targetRect() == target)
    try press(point)
    try await waitUntil { tour.step == .pinned }
    try #require(model.selection == model.orderedItems.first)
    try await snapshot(host, "pinned", after: 520)
    try await Task.sleep(for: .milliseconds(450))
    #expect(model.scanning && tour.summary == nil && model.progress?.bytes == progress)
    #expect(try targetRect() == target)
    try press(point)
    try await waitUntil { model.currentTitle == "Renders" && tour.step == .inside }
    try await waitUntil { !model.scanning }
    let reading = try #require(tour.summary)
    #expect(reading.files == 6 && reading.folders == 7)
    #expect(reading.largestFiles.map(\.name) == ["Sunrise.mov", "Orion.tiff", "Atlas.zip"])
    #expect(reading.leaders.map(\.name) == ["Renders", "Pictures", "Projects"])
    #expect(reading.bytes == rootBytes)
    try await snapshot(host, "inside", after: 850)
    try await click("Back") { $0.midX > 255 && $0.midX < 405 && $0.midY < 90 }
    try await waitUntil { tour.step == .report }
    #expect(tour.practice == nil && tour.summary?.title == "Studio")
    try await snapshot(host, "report", after: 1500)
    try await click("Open practice folder") { $0.midX > 600 && $0.midY > 480 && $0.width > 110 }
    try await waitUntil { tour.step == .files || tour.practiceError != nil }
    let practice = try #require(tour.practice, "Creation failed with \(String(describing: tour.practiceError))")
    let samples = practice.folder.items
    #expect(Set(samples.map(\.name)) == ["Moonlight.txt", "Stardust.txt"])
    let contents = try samples.map { try Data(contentsOf: $0.id) }
    #expect(practice.map.currentURL == practice.folder.scan.rootURL)
    try await Task.sleep(for: .milliseconds(650))
    try await snapshot(host, "practice", after: 200)
    let stage = try #require(treemapStage(in: host))
    func tiles() -> [CALayer] {
        (stage.contentContainer.sublayers ?? []).filter { $0.sublayers?.first is CAGradientLayer }
    }
    for index in 0..<2 {
        try await waitUntil { tiles().count == 2 - index }
        try await Task.sleep(for: .milliseconds(450))
        let tile = try #require(tiles().first)
        let layer = try #require(stage.layer)
        let point = layer.convert(CGPoint(x: tile.frame.minX + 12, y: tile.frame.minY + 12), from: stage.contentContainer)
        stage.trackPointerImmediate(point)
        try #require(stage.toolTip?.contains("Add ") == true)
        let hit = host.hitTest(stage.convert(point, to: host.superview))
        try #require(hit === stage, "Tile at \(point) in \(stage.bounds) hit \(String(describing: hit))")
        let event = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: stage.convert(point, to: nil),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        stage.mouseDown(with: event)
        try #require(practice.map.pendingRemoval != nil && practice.map.collection.count == index)
        try await snapshot(host, "remove-\(index)", after: 400)
        stage.mouseDown(with: event)
        try #require(practice.map.collection.count == index + 1)
        #expect(model.collection.map(\.id) == [keep.id] && !model.showCollection)
        #expect(samples.allSatisfy { $0.isValid() })
        try await snapshot(host, "flight-\(index)", after: 1300)
        try await waitUntil { tiles().count == 1 - index }
        if index == 0 {
            try await snapshot(host, "remaining", after: 600)
            #expect(!tour.readyToReview)
        }
    }
    try #require(tour.readyToReview)
    try await snapshot(host, "collected", after: 320)
    try await click("Collection") { $0.midX < 230 && $0.midY > 555 }
    try #require(tour.step == .review)
    try await snapshot(host, "review", after: 500)
    try await click("Move to Trash") { $0.midX > 540 && $0.midX < 760 && $0.midY > 325 && $0.width > 90 }
    try await snapshot(host, "confirm", after: 500)
    try #require(tour.step == .review && samples.allSatisfy { $0.isValid() } && keep.isValid())
    try await click("Confirm practice only") { $0.midX > 240 && $0.midX < 450 && $0.midY > 325 && $0.width > 90 }
    try #require(tour.movingPractice || tour.step == .trashed || tour.practiceError != nil,
                 "Practice confirmation did not start the move; tour is at \(tour.step)")
    try await waitUntil { tour.step == .trashed || tour.practiceError != nil }
    let destinations = tour.trashedURLs
    defer { for url in destinations { try? FileManager.default.removeItem(at: url) } }
    try #require(Set(destinations).count == 2)
    #expect(try destinations.map { try Data(contentsOf: $0) } == contents)
    #expect(!FileManager.default.fileExists(atPath: practice.folder.scan.rootURL.path))
    #expect(model.collection.map(\.id) == [keep.id] && keep.isValid())
    try await snapshot(host, "trashed", after: 600)
    try await click("Back to my map") { $0.midX > 550 && $0.midY > 270 && $0.width > 110 }
    #expect(tour.step == .inactive && model.currentURL == driveURL && model.result?.files == reading.files)
    #expect(tour.summary == nil && FirstScanTour(defaults: defaults).step == .inactive)
    try await snapshot(host, "regular", after: 750)
    model.replayTour()
    #expect(tour.step == .launch && model.onOverview && !model.hasPresentedIntro)
}

private var renderDirectory: String? { ProcessInfo.processInfo.environment["SPACE_ATLAS_TOUR_RENDER_DIR"] }

@MainActor @Test func renderLaunchFrames() async throws {
    guard renderDirectory != nil else { return }
    for frame in [18, 35, 45, 51, 55, 60, 64] {
        let view = ZStack {
            if let sky = AtlasBackdrop.sky { Image(decorative: sky, scale: 1).resizable() }
            LaunchFrame(elapsed: Double(frame) / 10)
        }
        .frame(width: 1260, height: 790)
        let host = NSHostingView(rootView: view)
        let window = tourWindow(host)
        defer { window.contentView = nil; window.close() }
        try await snapshot(host, "launch-\(frame)", after: 240)
    }
}

@MainActor private func tourWindow(_ host: NSView) -> NSWindow {
    host.frame = NSRect(origin: .zero, size: host.fittingSize)
    let window = NSWindow(contentRect: host.frame, styleMask: [.titled, .fullSizeContentView],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.contentView = host
    window.appearance = NSAppearance(named: .darkAqua)
    window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
    window.orderBack(nil)
    host.layoutSubtreeIfNeeded()
    return window
}

@MainActor private func snapshot(_ host: NSView, _ name: String, after delay: Int) async throws {
    guard let output = renderDirectory else { return }
    try await Task.sleep(for: .milliseconds(delay))
    host.layoutSubtreeIfNeeded()
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    try bitmap.representation(using: .png, properties: [:])?.write(to: URL(filePath: output).appending(path: name + ".png"))
}

@MainActor private func preparedPracticeTour() async throws -> FirstScanTour {
    let tour = FirstScanTour(replay: true)
    tour.launched()
    let id = UUID()
    let checkpoint = try #require(tour.begin(id: id, estimate: nil))
    let worker = Task { try await checkpoint(.max) }
    defer { worker.cancel() }
    try await waitUntil { tour.step == .paused }
    tour.openingMap()
    tour.mapOpened()
    tour.showResults()
    try await worker.value
    tour.openPractice()
    #expect(tour.step == .waiting && tour.practice == nil)
    tour.measured(TourSummary(title: "Empty", bytes: 0, files: 0, folders: 1, skipped: 0,
                              largestFiles: [], leaders: []), id: id)
    try #require(tour.step == .report)
    tour.openPractice()
    try await waitUntil { tour.step == .files || tour.practiceError != nil }
    try #require(tour.step == .files)
    return tour
}

@MainActor @Test func practiceRestoresIndividualTilesAndCleansUpOnSkipReplayAndCancellation() async throws {
    for action in ["skip", "replay", "cancel"] {
        let tour = try await preparedPracticeTour()
        let practice = try #require(tour.practice)
        let folder = practice.folder.scan.rootURL
        let map = practice.map
        try #require(map.orderedItems.count == 2)
        map.stage(map.orderedItems[1])
        tour.openReview()
        #expect(!tour.reviewing)
        map.stage(map.orderedItems[0])
        tour.openReview()
        let first = try #require(map.collection.first)
        tour.restorePractice(first)
        #expect(map.collection.count == 1 && !map.isCollected(first) && tour.step == .files)
        map.stage(map.orderedItems[1])
        tour.openReview()
        #expect(tour.reviewing)
        tour.closeReview()
        #expect(tour.readyToReview && practice.folder.items.allSatisfy { $0.isValid() })
        switch action {
        case "skip": tour.finish()
        case "replay": tour.replay()
        default: tour.interrupt()
        }
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(tour.practice == nil && !tour.guidingMap)
    }
}

@MainActor @Test func practiceRefusesToTrashOrDiscardAReplacement() async throws {
    let tour = try await preparedPracticeTour()
    let practice = try #require(tour.practice)
    let url = try #require(practice.folder.items.last?.id)
    let folder = practice.folder.scan.rootURL
    defer { try? FileManager.default.removeItem(at: folder) }
    let replacement = Data("Keep this file".utf8)
    try replacement.write(to: url, options: .atomic)
    for index in practice.map.orderedItems { practice.map.stage(index) }
    tour.openReview()
    await tour.trashPractice()
    #expect(tour.practiceError != nil && tour.trashedURLs.isEmpty)
    practice.folder.discard()
    #expect(try Data(contentsOf: url) == replacement)
    tour.openPractice()
    try await waitUntil { tour.step == .files }
    #expect(tour.practice?.folder.scan.rootURL != folder)
    tour.finish()
}
