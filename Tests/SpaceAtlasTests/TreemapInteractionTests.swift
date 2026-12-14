import AppKit
import AtlasCore
import SwiftUI
import Testing
@testable import SpaceAtlas

@MainActor
@Test(arguments: [1, 2], [false, true])
func treemapRevealsOnFirstClickAndOpensOnNextClick(clickCount: Int, compact: Bool) async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    let folder = root.appending(path: "Child")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try Data(repeating: 1, count: 8192).write(to: folder.appending(path: "file.bin"))
    try Data([1]).write(to: folder.appending(path: ".settings"))
    for name in ["notes.txt", "readme.md"] {
        try Data([2]).write(to: folder.appending(path: name))
    }

    let model = AtlasModel()
    model.scan(url: root)
    try await waitUntil { model.verified }
    let result = try #require(model.result)
    let index = try #require(model.orderedItems.first)
    let scope = try #require(model.presentedURL ?? model.currentURL)
    let map = MapView(model: model, result: result, indices: [index], selection: nil, scope: scope)
    let host = NSHostingView(rootView: map)
    host.frame = NSRect(x: 0, y: 0, width: compact ? 192 : 420, height: compact ? 120 : 300)
    host.layoutSubtreeIfNeeded()
    let stage = try #require(treemapStage(in: host))
    let stageLayer = try #require(stage.layer)
    let backdrop = CALayer()
    backdrop.frame = stage.bounds
    backdrop.backgroundColor = NSColor.blue.cgColor
    stageLayer.insertSublayer(backdrop, below: stage.contentContainer)
    let point = stage.convert(NSPoint(x: stage.bounds.midX, y: stage.bounds.midY), to: nil)
    let moved = try #require(NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
                                                 timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
                                                 clickCount: 0, pressure: 0))
    let surface = try #require(stage.contentContainer.sublayers?.lazy.compactMap { tile in
        tile.sublayers?.first { $0 is CAGradientLayer }
    }.first)
    let tileLayer = try #require(surface.superlayer)
    let label = try #require(tileLayer.sublayers?.first { $0 !== surface })
    let restingLabelPosition = label.position
    stage.mouseMoved(with: moved)
    #expect(surface.mask == nil)
    // A map with measured sizes starts at its real geometry, not a scan replay.
    #expect(surface.superlayer?.animation(forKey: "treemap.drill.bounds") == nil)
    #expect(surface.superlayer?.animation(forKey: "treemap.entrance") == nil)
    let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    let identity = try #require(result.nodes[index].identity)
    let request = FolderPeekRequest(url: result.url(for: index), identity: identity)
    func card() -> TilePreviewHost? { stage.subviews.compactMap { $0 as? TilePreviewHost }.first }
    try await waitUntil { card() != nil }
    let preview = try #require(card())
    let hoverFrame = preview.frame
    #expect(stage.bounds.contains(hoverFrame))
    #expect(preview.rootView.title == "Child")
    #expect(preview.rootView.sizeLabel == formatBytes(model.metric.value(result.nodes[index])))
    #expect(preview.hitTest(point) == nil)
    #expect(hoverFrame.size == (compact ? stage.bounds.size : surface.bounds.size))
    let light = try #require(stageLayer.sublayers?.first { $0.zPosition == 13 })
    let previewLayer = try #require(preview.layer)
    // The actual file identity layer must paint above the preview and its glow.
    let overlay = try #require(label.superlayer)
    let overlayView = try #require(stage.subviews.first { $0.layer === overlay })
    #expect(overlayView.hitTest(point) == nil)
    #expect(overlay.zPosition > max(light.zPosition, previewLayer.zPosition))
    #expect(label.opacity == 1)
    #expect(label.position == CGPoint(x: tileLayer.frame.midX, y: tileLayer.frame.midY))
    if animate { try await Task.sleep(for: .milliseconds(220)) }
    // Sample a marker on the real label in the middle of the opaque aperture.
    // A z-position by itself doesn't prove that AppKit rendered it on top.
    let marker = CALayer()
    marker.frame = CGRect(x: label.bounds.midX - 3, y: label.bounds.midY - 3, width: 6, height: 6)
    marker.backgroundColor = NSColor.magenta.cgColor
    label.addSublayer(marker)
    let foreground = try treemapPixel(renderTreemap(stage), at: stage.convert(point, from: nil))
    marker.removeFromSuperlayer()
    #expect(foreground.redComponent > 0.9 && foreground.blueComponent > 0.9 && foreground.greenComponent < 0.1)
    let aperture = preview.rootView.aperture
    let spot = try #require(aperture.spotlight)
    #expect(spot.rect.size == surface.bounds.size)
    #expect(spot.radius < min(spot.rect.width, spot.rect.height) / 2)
    let offset = stage.convert(CGPoint(x: stage.bounds.width * 0.25, y: stage.bounds.height * 0.32), to: nil)
    stage.mouseMoved(with: try #require(NSEvent.mouseEvent(with: .mouseMoved, location: offset, modifierFlags: [],
            timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)))
    #expect(aperture.spotlight?.center.x ?? 1 < 0.3)
    #expect(aperture.spotlight?.center.y ?? 1 < 0.36)
    #expect(preview.rootView.aperture === aperture)
    #expect(surface.mask == nil)
    #expect((0.42...0.50).contains(surface.opacity))
    #expect(surface.superlayer?.opacity == 1)
    // The glass should reveal the backdrop outside the aperture, not its preview cards.
    if animate { try await Task.sleep(for: .milliseconds(220)) }
    light.isHidden = true
    let hovering = try renderTreemap(stage)
    light.isHidden = false
    let hoverIndices = preview.rootView.listing.orderedIndices
    let listing = try #require(request.cached())
    #expect(listing.previewIndices(limit: 3).map { listing.scan.nodes[$0].name }.contains(".settings"))
    let controls = try #require(stage.subviews.first { $0.layer?.zPosition == 14.5 }?.layer)
    let arrow = try #require(controls.sublayers?.first?.sublayers?.first { $0.name == "expandButton" })
    #expect(!arrow.isHidden && arrow.sublayers?.first?.contents != nil)
    #expect(controls.zPosition > max(light.zPosition, previewLayer.zPosition))
    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        #expect(surface.superlayer?.animation(forKey: "hoverLift") != nil)
    }
    #expect(model.selection == nil)
    stage.mouseExited(with: moved)
    if animate {
        #expect(preview.superview === stage)
        #expect(preview.isSpotlight)
        #expect(label.superlayer === overlay)
        for layer in [light, try #require(preview.layer)] {
            let fade = layer.animation(forKey: "treemap.opacity") as? CABasicAnimation
            #expect((fade?.toValue as? NSNumber)?.doubleValue == 0)
        }
        // Re-entering mid-fade reuses the grid instead of flashing a new card.
        stage.mouseMoved(with: moved)
        #expect(card() === preview)
        #expect(preview.layer?.opacity == 1)
        stage.mouseExited(with: moved)
        try await waitUntil { preview.superview == nil }
    }
    #expect(card() == nil)
    #expect(label.superlayer === tileLayer)
    #expect(label.position == restingLabelPosition)
    let resting = try renderTreemap(stage)
    let cursor = stage.convert(offset, from: nil)
    let interiorOutsideLens = CGPoint(x: stage.bounds.width * 0.86, y: stage.bounds.height * 0.76)
    let hoveredCenter = try treemapPixel(hovering, at: cursor)
    let restingCenter = try treemapPixel(resting, at: cursor)
    #expect(hoveredCenter != restingCenter)
    let hoveredOutside = try treemapPixel(hovering, at: interiorOutsideLens)
    let restingOutside = try treemapPixel(resting, at: interiorOutsideLens)
    #expect(surface.opacity == 1)
    #expect((0.44...0.60).contains(hoveredOutside.blueComponent - restingOutside.blueComponent))
    #expect(hoveredOutside.redComponent > 0.12)
    stage.mouseMoved(with: moved)
    let hoveredAgain = try #require(card())
    if animate {
        for layer in [light, try #require(hoveredAgain.layer)] {
            let fade = layer.animation(forKey: "treemap.opacity") as? CABasicAnimation
            #expect((fade?.fromValue as? NSNumber)?.doubleValue == 0)
            #expect((fade?.toValue as? NSNumber)?.doubleValue == 1)
        }
    }

    let firstClick = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                                                     timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
                                                     clickCount: 1, pressure: 1))
    stage.mouseDown(with: firstClick)
    #expect(model.selection == index)
    let selected = try #require(card())
    #expect(selected === hoveredAgain)
    #expect(!selected.isSpotlight)
    #expect(label.superlayer === tileLayer)
    #expect(selected.frame == hoverFrame)
    #expect(selected.rootView.title == preview.rootView.title)
    #expect(selected.rootView.listing.orderedIndices == hoverIndices)
    #expect(model.currentTitle != "Child")
    if animate { try await Task.sleep(for: .milliseconds(220)) }
    let pinned = try renderTreemap(stage)
    let pinnedOutside = try treemapPixel(pinned, at: interiorOutsideLens)
    #expect(pinnedOutside != restingOutside)

    if clickCount == 1 {
        stage.mouseExited(with: moved)
        #expect(surface.mask == nil)
        #expect(card() === selected)
    }
    let secondClick = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                                                      timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1,
                                                      clickCount: clickCount, pressure: 1))
    stage.mouseDown(with: secondClick)
    try await waitUntil { model.currentTitle == "Child" }
}

@MainActor
@Test(arguments: [false, true])
func expandOpensFileOrFolderPreviewFromSmallAndLargeTiles(isDirectory: Bool) async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let itemURL = root.appending(path: isDirectory ? "Folder" : "notes.txt")
    if isDirectory {
        try FileManager.default.createDirectory(at: itemURL, withIntermediateDirectories: true)
        try Data([1]).write(to: itemURL.appending(path: "child.txt"))
    } else {
        try Data([1]).write(to: itemURL)
    }
    let model = AtlasModel()
    model.scan(url: root)
    try await waitUntil { model.verified }
    let result = try #require(model.result)
    let map = MapView(model: model, result: result, indices: model.orderedItems, selection: nil, scope: root)
    var restingWidths: [CGFloat] = []

    for size in [CGSize(width: 78, height: 61), CGSize(width: 480, height: 360)] {
        let host = NSHostingView(rootView: map)
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        let stage = try #require(treemapStage(in: host))
        let controls = try #require(stage.subviews.first { $0.layer?.zPosition == 14.5 }?.layer?.sublayers?.first)
        let expand = try #require(controls.sublayers?.first { $0.name == "expandButton" })
        let light = try #require(stage.layer?.sublayers?.first { $0.zPosition == 13 })
        let surface = try #require(stage.contentContainer.sublayers?.lazy.compactMap { tile in
            tile.sublayers?.first { $0 is CAGradientLayer }
        }.first)
        stage.trackPointerImmediate(CGPoint(x: stage.bounds.midX, y: stage.bounds.maxY - 5))
        #expect(!controls.isHidden && !expand.isHidden)

        let restingWidth = expand.frame.width
        restingWidths.append(restingWidth)
        let point = CGPoint(x: controls.frame.minX + expand.frame.midX, y: controls.frame.minY + expand.frame.midY)
        stage.trackPointerImmediate(point)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            #expect(expand.frame.width > restingWidth)
        }
        if size.width < 100 {
            #expect(light.isHidden)
            #expect(surface.opacity == 1)
            #expect(!stage.subviews.contains { $0 is TilePreviewHost })
        }

        let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: stage.convert(point, to: nil),
            modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        stage.mouseDown(with: click)
        let item = try #require(model.preview)
        #expect(item.url.path == itemURL.path)
        #expect(item.isDirectory == isDirectory)
        #expect(model.currentURL == root)
        #expect(model.selection == nil)
        if isDirectory {
            let listing = try #require(await item.loadFolderContents(in: model))
            #expect(listing.orderedIndices.map { listing.scan.nodes[$0].name } == ["child.txt"])
        }
        model.preview = nil
    }
    #expect(restingWidths[1] > restingWidths[0])
}

@MainActor
@Test func folderPeekMovesOnlyIconsThatOverlapTheForeground() {
    let cell = CGRect(x: 10, y: 10, width: 200, height: 140)
    let folderOverIcon = CGRect(x: 90, y: 48, width: 40, height: 48)
    let offset = FolderPeek.iconOffset(in: cell, avoiding: folderOverIcon, glyphSize: 30, hasSize: false)
    #expect(abs(offset.width) >= 43)
    #expect(offset.height == 0)
    let folderAwayFromIcon = folderOverIcon.offsetBy(dx: 160, dy: 0)
    #expect(FolderPeek.iconOffset(in: cell, avoiding: folderAwayFromIcon, glyphSize: 30, hasSize: false) == .zero)
}

@MainActor
@Test func cachedFolderZoomPreservesMeasuredSizes() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    let child = root.appending(path: "Child")
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    for size in [4096, 8192, 16384] {
        try Data(repeating: 1, count: size).write(to: child.appending(path: "\(size).bin"))
    }

    let model = AtlasModel()
    model.scan(url: root)
    try await waitUntil { model.verified }
    let childIndex = try #require(model.orderedItems.first)
    model.open(childIndex)
    try await waitUntil { model.currentTitle == "Child" && model.verified }
    model.goUp()

    func map() throws -> MapView {
        let result = try #require(model.result)
        return MapView(model: model, result: result, indices: model.orderedItems,
                       selection: nil, scope: result.rootURL)
    }
    let host = try NSHostingView(rootView: map())
    host.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
    host.layoutSubtreeIfNeeded()
    let stage = try #require(treemapStage(in: host))
    model.open(childIndex)
    #expect(model.verified && !model.scanning)
    #expect(model.result?.nodes.first?.logical == 28672)
    host.rootView = try map()
    host.layoutSubtreeIfNeeded()

    let zoom = stage.contentContainer.animation(forKey: "treemap.zoom") as? CABasicAnimation
    if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        #expect(zoom == nil)
    } else {
        #expect(zoom != nil)
        #expect(stage.contentContainer.sublayers?.filter { $0.sublayers?.first is CAGradientLayer }.count == 3)
    }
}

@MainActor
@Test func liveTreemapUpdatesKeepTheSpotlightOnTheHoveredFolder() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    for (name, bytes) in [("A", 65536), ("B", 16384)] {
        let folder = root.appending(path: name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(repeating: 1, count: bytes).write(to: folder.appending(path: "file.bin"))
    }
    defer { try? FileManager.default.removeItem(at: root) }
    let model = AtlasModel()
    model.metric = .logical
    model.scan(url: root)
    try await waitUntil { model.verified }
    let initial = try #require(model.result)
    func map(_ result: ScanResult) -> MapView {
        MapView(model: model, result: result, indices: result.nodes[0].children, selection: nil, scope: root)
    }
    let host = NSHostingView(rootView: map(initial))
    host.frame = CGRect(x: 0, y: 0, width: 620, height: 410)
    host.layoutSubtreeIfNeeded()
    let stage = try #require(treemapStage(in: host))
    let pointer = CGPoint(x: stage.bounds.width * 0.24, y: stage.bounds.height * 0.36)
    let moved = try #require(NSEvent.mouseEvent(with: .mouseMoved, location: stage.convert(pointer, to: nil),
        modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
    stage.mouseMoved(with: moved)
    func card() -> TilePreviewHost? { stage.subviews.compactMap { $0 as? TilePreviewHost }.first }
    try await waitUntil { card() != nil }
    let preview = try #require(card())
    #expect(preview.rootView.title == "A")
    let initialFrame = preview.frame

    try Data(repeating: 2, count: 32768).write(to: root.appending(path: "B/file.bin"))
    let newer = try await DiskScanner.scanFolder(root)
    model.scanning = true
    host.rootView = map(newer)
    host.layoutSubtreeIfNeeded()

    #expect(card() === preview)
    #expect(preview.frame.size != initialFrame.size)
    let spot = try #require(preview.rootView.aperture.spotlight)
    let centerX = preview.frame.minX + spot.rect.minX + spot.rect.width * spot.center.x
    let centerY = preview.frame.minY + spot.rect.minY + spot.rect.height * spot.center.y
    #expect(abs(centerX - pointer.x) < 0.01 && abs(centerY - pointer.y) < 0.01)

    // Also grow the hovered folder itself so sizeLabel and frame update together,
    // and ensure exiting keeps its fade-out across live scan updates.
    let stageLayer = try #require(stage.layer)
    let backdrop = CALayer()
    backdrop.frame = stage.bounds
    backdrop.backgroundColor = NSColor.blue.cgColor
    stageLayer.insertSublayer(backdrop, below: stage.contentContainer)
    try Data(repeating: 3, count: 131072).write(to: root.appending(path: "A/file.bin"))
    let grown = try await DiskScanner.scanFolder(root)
    host.rootView = map(grown)
    host.layoutSubtreeIfNeeded()
    #expect(card() === preview)
    #expect(preview.rootView.sizeLabel == formatBytes(131072))
    let grownSpot = try #require(preview.rootView.aperture.spotlight)
    let grownX = preview.frame.minX + grownSpot.rect.minX + grownSpot.rect.width * grownSpot.center.x
    let grownY = preview.frame.minY + grownSpot.rect.minY + grownSpot.rect.height * grownSpot.center.y
    #expect(abs(grownX - pointer.x) < 0.01 && abs(grownY - pointer.y) < 0.01)
    let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    if animate { try await Task.sleep(for: .milliseconds(220)) }
    let tileLayer = try #require(stage.contentContainer.sublayers?.first { $0.frame == preview.frame })
    let surface = try #require(tileLayer.sublayers?.first { $0 is CAGradientLayer })
    #expect((0.42...0.50).contains(surface.opacity))
    let overlay = try #require(stage.subviews.first { $0.layer?.zPosition == 14 }?.layer)
    #expect(overlay.sublayers?.count == 1)
    let liveShot = try renderTreemap(stage)
    let liveOutside = try treemapPixel(liveShot, at: CGPoint(x: preview.frame.maxX - 18, y: preview.frame.maxY - 18))
    #expect(liveOutside.blueComponent > 0.40)

    try Data(repeating: 4, count: 65536).write(to: root.appending(path: "B/file.bin"))
    let tick = try await DiskScanner.scanFolder(root)
    stage.mouseExited(with: moved)
    if animate {
        host.rootView = map(tick)
        host.layoutSubtreeIfNeeded()
        #expect(preview.superview === stage)
        try await waitUntil { preview.superview == nil }
    }
}

@MainActor
@Test func clickingATileInMapViewDuringFirstScanOpensItWithoutStoppingScan() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let nested = root.appending(path: "Child/Nested")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try Data(repeating: 9, count: 8192).write(to: nested.appending(path: "file.bin"))

    let model = AtlasModel()
    model.metric = .logical
    let gate = AsyncStream<Void>.makeStream()
    defer { gate.continuation.finish() }
    model.beforeScanCompletion = {
        for await _ in gate.stream { break }
    }
    model.scan(url: root)
    let initialScanID = model.scanID
    try await waitUntil { model.scanning && !model.orderedItems.isEmpty }

    func map() throws -> MapView {
        MapView(model: model, result: try #require(model.result), indices: model.orderedItems,
                selection: model.selection, scope: try #require(model.presentedURL ?? model.currentURL))
    }
    let host = NSHostingView(rootView: try map())
    host.frame = CGRect(x: 0, y: 0, width: 620, height: 410)
    host.layoutSubtreeIfNeeded()
    let stage = try #require(treemapStage(in: host))
    let firstTile = try #require(stage.contentContainer.sublayers?.first { $0.sublayers?.first is CAGradientLayer })
    let local = CGPoint(x: firstTile.frame.midX, y: firstTile.frame.midY)
    let point = stage.convert(local, to: nil)
    func click(_ count: Int) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                                       timestamp: 0, windowNumber: 0, context: nil, eventNumber: count,
                                       clickCount: count, pressure: 1))
    }

    // Hover then click twice directly on the stage during the active first scan.
    stage.mouseMoved(with: try #require(NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
                                                           timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
                                                           clickCount: 0, pressure: 0)))
    stage.mouseDown(with: try click(1))
    #expect(model.selection != nil)
    host.rootView = try map()
    host.layoutSubtreeIfNeeded()

    stage.mouseDown(with: try click(2))
    try await waitUntil { model.currentTitle == "Child" }
    #expect(model.scanning && model.scanID == initialScanID)

    host.rootView = try map()
    host.layoutSubtreeIfNeeded()
    gate.continuation.finish()
    try await waitUntil { model.verified && !model.scanning }
    #expect(model.currentTitle == "Child")
    #expect(model.result?.nodes.first?.logical == 8192)
}

@MainActor
private func renderTreemap(_ stage: StageTransitionHost) throws -> NSBitmapImageRep {
    stage.layoutSubtreeIfNeeded()
    let bitmap = try #require(stage.bitmapImageRepForCachingDisplay(in: stage.bounds))
    stage.cacheDisplay(in: stage.bounds, to: bitmap)
    return bitmap
}

private func treemapPixel(_ bitmap: NSBitmapImageRep, at point: CGPoint) throws -> NSColor {
    let x = Int(point.x * CGFloat(bitmap.pixelsWide) / bitmap.size.width)
    let y = Int(point.y * CGFloat(bitmap.pixelsHigh) / bitmap.size.height)
    return try #require(bitmap.colorAt(x: x, y: y))
}

@MainActor
func treemapStage(in view: NSView) -> StageTransitionHost? {
    if let stage = view as? StageTransitionHost { return stage }
    for child in view.subviews {
        if let stage = treemapStage(in: child) { return stage }
    }
    return nil
}

@MainActor
@Test func zoomUsesClickedBoundsAndSuppressesSpotlightUntilSettled() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    for (name, bytes) in [("A", 65536), ("B", 24576)] {
        let folder = root.appending(path: name).appending(path: "Nested")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(repeating: 7, count: bytes).write(to: folder.appending(path: "record.bin"))
    }
    let model = AtlasModel()
    model.metric = .logical
    model.start(Location(title: "Studio", url: root, icon: "folder", usage: nil))
    try await waitUntil { model.verified }
    let initialScan = try #require(model.lastScannedAt)
    func map() throws -> MapView {
        MapView(model: model, result: try #require(model.result), indices: model.orderedItems,
                selection: model.selection, scope: try #require(model.currentURL))
    }
    let host = NSHostingView(rootView: try map())
    host.frame = CGRect(x: 0, y: 0, width: 620, height: 410)
    host.layoutSubtreeIfNeeded()
    let stage = try #require(treemapStage(in: host))
    let tiles = (stage.contentContainer.sublayers ?? []).filter { $0.sublayers?.first is CAGradientLayer }
    let tile = try #require(tiles.min { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height })
    let label = try #require(tile.sublayers?.first { !($0 is CAGradientLayer) })
    let seed = tile.frame
    let local = CGPoint(x: seed.midX, y: seed.midY)
    let point = stage.convert(local, to: nil)
    func event(_ type: NSEvent.EventType) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                       windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }
    stage.mouseMoved(with: try event(.mouseMoved))
    #expect(label.superlayer !== tile)
    #expect(abs(label.position.x - local.x) < 0.01 && abs(label.position.y - local.y) < 0.01)
    stage.mouseDown(with: try event(.leftMouseDown))
    try await waitUntil { stage.subviews.contains { $0 is TilePreviewHost } }
    stage.mouseDown(with: try event(.leftMouseDown))
    try await waitUntil { model.currentTitle == "B" }
    #expect(!model.scanning && model.lastScannedAt == initialScan)
    host.rootView = try map()
    host.layoutSubtreeIfNeeded()
    #expect(model.breadcrumbs.map(model.label) == ["Studio", "B"])
    #expect(model.breadcrumbSize(root)?.contains(formatBytes(90112)) == true)
    #expect(model.result?.nodes.first?.logical == 24576)
    #expect(model.breadcrumbSize(try #require(model.currentURL))?.contains(formatBytes(24576)) == true)
    let moving = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    if moving {
        let zoom = try #require(stage.contentContainer.animation(forKey: "treemap.zoom") as? CABasicAnimation)
        let start = try #require((zoom.fromValue as? NSValue)?.caTransform3DValue)
        #expect(abs(start.m11 * stage.bounds.width - seed.width) < 0.01)
        #expect(abs(start.m22 * stage.bounds.height - seed.height) < 0.01)
        #expect(abs(start.m41 + stage.bounds.midX - seed.midX) < 0.01)
        #expect(abs(start.m42 + stage.bounds.midY - seed.midY) < 0.01)
        #expect(zoom.duration < 1.65)
        stage.mouseMoved(with: try event(.mouseMoved))
        try await Task.sleep(for: .milliseconds(180))
        #expect(!stage.subviews.contains { $0 is TilePreviewHost })
        #expect(stage.layer?.sublayers?.first { $0.zPosition == 11 }?.isHidden == true)
        try await Task.sleep(for: .milliseconds(330))
    }
    // A pointer that stopped over the map mid-zoom resumes without another event.
    if !moving { stage.mouseMoved(with: try event(.mouseMoved)) }
    try await waitUntil { stage.subviews.contains { $0 is TilePreviewHost } }
    let light = try #require(stage.layer?.sublayers?.first { $0.zPosition == 13 } as? CAGradientLayer)
    #expect(light.type == .radial && !light.isHidden)
    let outgoing = stage.contentContainer
    model.goUp()
    try await waitUntil { model.currentURL == root }
    host.rootView = try map()
    host.layoutSubtreeIfNeeded()
    #expect(!stage.subviews.contains { $0 is TilePreviewHost })
    if moving {
        let exit = try #require(outgoing.animation(forKey: "treemap.zoom") as? CABasicAnimation)
        let end = try #require((exit.toValue as? NSValue)?.caTransform3DValue)
        #expect(abs(end.m11 * stage.bounds.width - seed.width) < 0.01)
        #expect(light.isHidden)
        #expect(abs(end.m41 + stage.bounds.midX - seed.midX) < 0.01)
        stage.mouseMoved(with: try event(.mouseMoved))
        #expect(stage.layer?.sublayers?.first { $0.zPosition == 11 }?.isHidden == true)
        stage.mouseExited(with: try event(.mouseMoved))
        try await Task.sleep(for: .milliseconds(520))
        #expect(light.isHidden)
        #expect(!stage.subviews.contains { $0 is TilePreviewHost })
    }
}

@MainActor
@Test func spotlightShowsFolderGridBehindTranslucentTileAndHidesHeaderUntilClicked() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    for (name, bytes) in [("Alpha", 65536), ("Beta", 24576)] {
        let folder = root.appending(path: name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(repeating: 3, count: bytes).write(to: folder.appending(path: "item.bin"))
    }
    let model = AtlasModel()
    model.metric = .logical
    model.scan(url: root)
    try await waitUntil { model.verified }
    let result = try #require(model.result)
    let map = MapView(model: model, result: result, indices: model.orderedItems,
                      selection: model.selection, scope: try #require(model.currentURL))
    let host = NSHostingView(rootView: map)
    let window = NSWindow(
        contentRect: NSRect(x: 120, y: 120, width: 620, height: 410),
        styleMask: [.titled, .closable],
        backing: .buffered,
        defer: false
    )
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.appearance = NSAppearance(named: .darkAqua)
    window.orderBack(nil)
    defer {
        window.contentView = nil
        window.close()
    }
    host.frame = NSRect(x: 0, y: 0, width: 620, height: 410)
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(80))

    let stage = try #require(treemapStage(in: host))
    let tiles = (stage.contentContainer.sublayers ?? []).filter { $0.sublayers?.first is CAGradientLayer }
    #expect(tiles.count == 2)
    let firstPoint = stage.convert(NSPoint(x: tiles[0].frame.midX, y: tiles[0].frame.midY), to: nil)
    let secondPoint = stage.convert(NSPoint(x: tiles[1].frame.midX, y: tiles[1].frame.midY), to: nil)
    func event(_ type: NSEvent.EventType, at point: NSPoint, clickCount: Int = 1) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                       clickCount: clickCount, pressure: 1))
    }
    func backdropViews() -> [NSView] {
        stage.subviews.filter { ($0.layer?.zPosition ?? 0) < stage.contentContainer.zPosition }
    }

    stage.mouseMoved(with: try event(.mouseMoved, at: firstPoint))
    try await waitUntil { stage.subviews.contains { $0 is TilePreviewHost } }
    let backdrops = backdropViews()
    #expect(backdrops.count == 1)
    let backdrop = try #require(backdrops.first)
    #expect(!backdrop.isHidden)
    #expect(backdrop.layer?.masksToBounds == true)
    #expect(backdrop.layer?.cornerRadius == 6)
    #expect(backdrop.hitTest(firstPoint) == nil)
    #expect(backdrop.frame == tiles[0].frame)
    #expect(backdrop.subviews.contains { $0 is NSHostingView<AnyView> })

    // Verify TilePreview omits the top title/size bar in spotlight mode and shows it when pinned.
    let preview = try #require(stage.subviews.compactMap { $0 as? TilePreviewHost }.first)
    #expect(preview.rootView.aperture.foregroundIcon?.width ?? 0 > 0)
    let previewShotSpotlight = try renderView(preview)
    let headerSample = CGPoint(x: preview.bounds.width - 28, y: 15)
    let spotHeaderPixel = try treemapPixel(previewShotSpotlight, at: headerSample)
    #expect(spotHeaderPixel.alphaComponent < 0.05)

    // Verify icon enlarges while text shrinks and fades very transparent under the spotlight.
    let overlayLayer = try #require(stage.subviews.first { $0.layer?.zPosition == 14 }?.layer)
    let elevatedLabel = try #require(overlayLayer.sublayers?.first)
    let iconLayer = try #require(elevatedLabel.sublayers?.first)
    let textLayer = try #require(elevatedLabel.sublayers?.last)
    #expect(iconLayer.transform.m11 > 1.15)
    #expect(iconLayer.opacity == 1)
    #expect(textLayer.transform.m11 < 0.85)
    #expect(textLayer.opacity < 0.20)

    // Moving to another tile retires the outgoing backdrop and shows the new tile's backdrop.
    stage.mouseMoved(with: try event(.mouseMoved, at: secondPoint))
    try await waitUntil {
        backdropViews().count == 1 && backdropViews().first?.frame == tiles[1].frame
    }

    // Clicking pins the full card (revealing the header) and restores icon/text scale and opacity.
    stage.mouseDown(with: try event(.leftMouseDown, at: secondPoint))
    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        try await Task.sleep(for: .milliseconds(780))
    }
    let pinnedPreview = try #require(stage.subviews.compactMap { $0 as? TilePreviewHost }.first)
    #expect(!pinnedPreview.isSpotlight)
    #expect(backdropViews().isEmpty)
    #expect(abs(iconLayer.transform.m11 - 1) < 0.01)
    #expect(abs(textLayer.transform.m11 - 1) < 0.01)
    #expect(textLayer.opacity == 1)
    let previewShotPinned = try renderView(pinnedPreview)
    let pinnedHeaderStrip = (10...22).map { y in
        (try? treemapPixel(previewShotPinned, at: CGPoint(x: pinnedPreview.bounds.width - 28, y: CGFloat(y))))?.redComponent ?? 0
    }.max() ?? 0
    #expect(pinnedHeaderStrip > 0.5)
}

@MainActor
@Test func hoverTrashButtonStagesItemAndAnimatesSquareToGlowingOrbIntoCollection() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    for (name, bytes) in [("Alpha", 65536), ("Beta", 24576)] {
        let folder = root.appending(path: name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(repeating: 4, count: bytes).write(to: folder.appending(path: "data.bin"))
    }
    let model = AtlasModel()
    model.metric = .logical
    model.scan(url: root)
    try await waitUntil { model.verified }
    let result = try #require(model.result)
    let indices = model.orderedItems
    let scope = try #require(model.presentedURL ?? model.currentURL)

    // Build with MapView directly (not AtlasView) so the FSEvents monitor never resets
    // model.verified after the view subscribes — that reset makes trashCandidate return nil.
    var cues: [AtlasCue] = []
    model.feedback = { cues.append($0) }
    let flightCoordinator = CollectionFlightCoordinator()
    flightCoordinator.targetRect = CGRect(x: 18, y: 624, width: 22, height: 22)
    let mapView = ZStack {
        MapView(model: model, result: result, indices: indices, selection: nil, scope: scope)
        CollectionFlightOverlay(coordinator: flightCoordinator)
    }
    .environment(\.collectionFlight, flightCoordinator)
    .frame(width: 1020, height: 680)
    let host = NSHostingView(rootView: mapView)
    let window = NSWindow(
        contentRect: NSRect(x: 80, y: 80, width: 1020, height: 680),
        styleMask: [.titled, .closable],
        backing: .buffered,
        defer: false
    )
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.appearance = NSAppearance(named: .darkAqua)
    window.orderBack(nil)
    defer {
        window.contentView = nil
        window.close()
    }
    host.frame = NSRect(x: 0, y: 0, width: 1020, height: 680)
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(350))

    let stage = try #require(treemapStage(in: host))
    host.layoutSubtreeIfNeeded()
    // Give SwiftUI one async cycle to commit the initial layout.
    try await Task.sleep(for: .milliseconds(100))
    host.layoutSubtreeIfNeeded()

    let flightOverlay = try #require(firstSubview(ofType: CollectionFlightOverlayView.self, in: host))
    let tiles = (stage.contentContainer.sublayers ?? []).filter { $0.sublayers?.first is CAGradientLayer }
    #expect(tiles.count == 2)
    let targetTile = try #require(tiles.first)

    func mouseEvent(_ type: NSEvent.EventType, stagePoint: CGPoint, clickCount: Int = 1) throws -> NSEvent {
        let windowPoint = stage.convert(stagePoint, to: nil)
        return try #require(NSEvent.mouseEvent(with: type, location: windowPoint, modifierFlags: [],
                                               timestamp: 0, windowNumber: window.windowNumber,
                                               context: nil, eventNumber: 0, clickCount: clickCount, pressure: 1))
    }

    // Convert tile frame from contentContainer coordinates to stage view coordinates.
    // contentContainer is centered in the stage view (position == bounds.midX, bounds.midY).
    let containerOrigin = stage.layer!.convert(CGPoint.zero, from: stage.contentContainer)
    func stagePoint(_ p: CGPoint) -> CGPoint {
        CGPoint(x: containerOrigin.x + p.x, y: containerOrigin.y + p.y)
    }

    // Hover tile center. Use trackPointerImmediate to bypass spotlightPaused (entrance animation).
    let tileCenter = stagePoint(CGPoint(x: targetTile.frame.midX, y: targetTile.frame.midY))
    stage.trackPointerImmediate(tileCenter)

    let controlsOverlay = try #require(stage.subviews.first { $0.layer?.zPosition == 14.5 })
    let controlsContainer = try #require(controlsOverlay.layer?.sublayers?.first)
    let trashLayer = try #require(controlsContainer.sublayers?.first { $0.name == "trashButton" })
    let trashIconLayer = try #require(trashLayer.sublayers?.first { $0.name == "trashIcon" })

    #expect(!controlsContainer.isHidden && controlsContainer.frame == targetTile.frame)
    #expect(!trashLayer.isHidden)
    #expect(trashLayer.frame.minX == 4 && trashLayer.frame.minY == 4)
    let restingButtonWidth = trashLayer.frame.width
    let restingIconWidth = trashIconLayer.bounds.width
    #expect(restingButtonWidth >= 22 && trashLayer.frame.height == restingButtonWidth)

    // Move directly over the left-side trash button: icon scales up.
    let trashPoint = stagePoint(CGPoint(x: targetTile.frame.minX + 12, y: targetTile.frame.minY + 12))
    stage.trackPointerImmediate(trashPoint)
    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        #expect(trashLayer.frame.width > restingButtonWidth)
        #expect(trashIconLayer.bounds.width > restingIconWidth)
    }
    #expect(stage.toolTip?.contains("Add ") == true)
    let collectedTitle = stage.toolTip?
        .replacingOccurrences(of: "Add ", with: "")
        .replacingOccurrences(of: " to Collection", with: "")

    // First click: opens confirmation pill (button expands with "Remove" label).
    stage.mouseDown(with: try mouseEvent(.leftMouseDown, stagePoint: trashPoint))
    #expect(model.collection.isEmpty, "first click should open confirmation, not stage yet")
    #expect(model.selection == nil)
    #expect(!controlsContainer.isHidden, "controls stay visible in confirming state")

    #expect(cues.isEmpty)

    // Second click on the confirmation: stages item, hides controls, launches flight.
    stage.mouseDown(with: try mouseEvent(.leftMouseDown, stagePoint: trashPoint))
    #expect(model.collection.count == 1)
    #expect(model.collection.first?.name == collectedTitle)
    #expect(model.selection == nil)
    #expect(model.currentURL == root)
    #expect(controlsContainer.isHidden)

    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        let carrier = try #require(flightOverlay.currentFlights.first)
        let shape = try #require(carrier.sublayers?.first { $0.name == "collectionFlightShape" })
        let glow = try #require(carrier.sublayers?.first { $0.name == "collectionFlightGlow" })

        let shapeGroup = try #require(shape.animation(forKey: "collection.shape") as? CAAnimationGroup)
        let boundsAnim = try #require(shapeGroup.animations?.first { ($0 as? CAPropertyAnimation)?.keyPath == "bounds" } as? CAKeyframeAnimation)
        let cornerAnim = try #require(shapeGroup.animations?.first { ($0 as? CAPropertyAnimation)?.keyPath == "cornerRadius" } as? CAKeyframeAnimation)
        let values = try #require(boundsAnim.values as? [NSValue]).map(\.rectValue.size)
        #expect(values.count == 3)
        #expect(abs(values[0].width - targetTile.frame.width) < 1)
        #expect(abs(values[1].width - 34) < 0.1 && abs(values[1].height - 34) < 0.1)
        #expect(values[2].width == CollectionFlightAnimator.dotDiameter && values[2].height == CollectionFlightAnimator.dotDiameter)

        let corners = try #require(cornerAnim.values as? [NSNumber]).map(\.doubleValue)
        #expect(corners == [6, 8, Double(CollectionFlightAnimator.dotDiameter * 0.5)])
        #expect(glow.animation(forKey: "collection.glow") != nil)

        let flightAnim = try #require(carrier.animation(forKey: "collection.flight") as? CAKeyframeAnimation)
        let endPoint = try #require(flightAnim.path?.currentPoint)
        #expect(endPoint.x == 29 && endPoint.y == 635 - CollectionFlightCoordinator.lift)
        #expect(targetTile.superlayer === stage.contentContainer)
        try await waitUntil { flightCoordinator.catching }
        #expect(targetTile.superlayer === stage.contentContainer)
        #expect(flightCoordinator.arrivalCount == 0)
        #expect(cues == [.gather])

        try await waitUntil { flightOverlay.currentFlights.isEmpty }
        #expect(flightOverlay.currentFlights.isEmpty)
    }

    // A catch removes the staged tile from layout but leaves real files intact.
    try await waitUntil { targetTile.superlayer !== stage.contentContainer }
    #expect(!flightCoordinator.catching && flightCoordinator.inFlight.isEmpty)
    #expect(flightCoordinator.arrivalCount == 1)
    let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    #expect(cues == (reduced ? [.collect] : [.gather, .land]))
    let remaining = try #require(tiles.last)
    #expect(abs(remaining.frame.width - stage.bounds.width + 4) < 1)
    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        #expect(targetTile.animation(forKey: "collection.pop") != nil)
        #expect(remaining.animation(forKey: "treemap.bounds") != nil)
    }
    let staged = try #require(model.collection.first)
    #expect(FileManager.default.fileExists(atPath: staged.id.path))
    model.stage(indices[0])
    #expect(model.collection.count == 1)
    model.collection.removeAll()
    try await waitUntil { remaining.frame.width < stage.bounds.width * 0.8 }
    #expect(stage.contentContainer.sublayers?.filter { $0.sublayers?.first is CAGradientLayer }.count == 2)
}

@MainActor
@Test func collectionSheetEmptyStateIsCenteredWithoutTitleText() async throws {
    let model = AtlasModel()
    let host = NSHostingView(rootView: CollectionView(model: model))
    let window = NSWindow(
        contentRect: NSRect(x: 100, y: 100, width: 560, height: 340),
        styleMask: [.titled, .closable],
        backing: .buffered,
        defer: false
    )
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.appearance = NSAppearance(named: .darkAqua)
    window.orderBack(nil)
    defer {
        window.contentView = nil
        window.close()
    }
    host.frame = NSRect(x: 0, y: 0, width: 560, height: 340)
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(80))

    let shot = try renderView(host)
    // The empty state keeps the top-left of the painted backdrop quiet.
    var topTitleBrightness: CGFloat = 0
    for y in stride(from: 20, through: 44, by: 4) {
        for x in stride(from: 28, through: 130, by: 6) {
            let c = try treemapPixel(shot, at: CGPoint(x: x, y: y))
            topTitleBrightness = max(topTitleBrightness, c.redComponent)
        }
    }
    #expect(topTitleBrightness < 0.22)

    // Verify empty-state icon & copy pixels are symmetrically centered around x = 280.
    var leftActive = 0
    var rightActive = 0
    for y in stride(from: 40, through: 220, by: 4) {
        for dx in stride(from: 20, through: 220, by: 4) {
            let l = try treemapPixel(shot, at: CGPoint(x: 280 - dx, y: y))
            let r = try treemapPixel(shot, at: CGPoint(x: 280 + dx, y: y))
            if l.redComponent > 0.25 { leftActive += 1 }
            if r.redComponent > 0.25 { rightActive += 1 }
        }
    }
    #expect(leftActive > 5 && rightActive > 5)
    #expect(abs(leftActive - rightActive) <= max(leftActive, rightActive) / 2)
}

@MainActor
private func firstSubview<T: NSView>(ofType type: T.Type, in view: NSView) -> T? {
    if let match = view as? T { return match }
    for child in view.subviews {
        if let match = firstSubview(ofType: type, in: child) { return match }
    }
    return nil
}

@MainActor
private func renderView(_ view: NSView) throws -> NSBitmapImageRep {
    view.layoutSubtreeIfNeeded()
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    return bitmap
}

/// Non-throwing variant that returns whether the condition was met before the timeout.
/// Uses Task.sleep to yield the main actor each iteration so deferred main-actor Tasks can fire.
@MainActor
private func waitUntilOrFalse(timeout: Duration = .seconds(3), _ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while !condition(), ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(50))
    }
    return condition()
}


@MainActor
@Test func fullRefreshRepopulatesOnlyTheVisibleFolderAndKeepsTheCollection() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let child = root.appending(path: "Studio", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    for name in ["logo", "artwork"] {
        try Data(repeating: 7, count: 8192).write(to: child.appending(path: name))
    }
    let model = AtlasModel()
    model.metric = .logical
    model.scan(url: root)
    try await waitUntil { model.verified }
    model.open(try #require(model.orderedItems.first))
    try await waitUntil { model.currentTitle == "Studio" && model.verified }
    model.stage(try #require(model.orderedItems.first))
    let originalPath = model.breadcrumbs
    let stageID = model.collection.first?.id
    let context = try #require(model.presentedURL)
    func map() throws -> MapView {
        MapView(model: model, result: try #require(model.result), indices: model.orderedItems,
                selection: model.selection, scope: context, completedRefresh: model.completedRefresh)
    }
    let host = NSHostingView(rootView: try map())
    host.frame = CGRect(x: 0, y: 0, width: 620, height: 410)
    host.layoutSubtreeIfNeeded()
    let stage = try #require(treemapStage(in: host))
    let gate = AsyncStream<Void>.makeStream()
    defer { gate.continuation.finish() }
    model.beforeScanCompletion = { for await _ in gate.stream { break } }
    try Data(repeating: 3, count: 16384).write(to: child.appending(path: "new"))
    model.fullRescan()
    let refresh = model.scanID
    #expect(model.currentURL == context && model.refreshingURL == context)
    #expect(model.completedRefresh == nil)
    #expect(model.result?.nodes[0].logical == 16384)
    model.fullRescan()
    #expect(model.scanID == refresh)
    gate.continuation.finish()
    try await waitUntil { !model.scanning }
    #expect(model.completedRefresh == refresh && model.refreshingURL == nil)
    #expect(model.breadcrumbs == originalPath)
    #expect(model.result?.nodes[0].logical == 32768)
    #expect(model.collection.first?.id == stageID)
    host.rootView = try map()
    host.layoutSubtreeIfNeeded()
    let tiles = try #require(stage.contentContainer.sublayers?.filter { $0.sublayers?.first is CAGradientLayer })
    #expect(tiles.count == 2)
    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        #expect(tiles.allSatisfy { $0.animation(forKey: "treemap.repopulate") != nil })
    }
    model.fullRescan()
    model.cancel()
    #expect(model.completedRefresh == refresh && model.refreshingURL == nil)
    #expect(model.result?.nodes[0].logical == 32768)
}

@MainActor
@Test(arguments: [false, true])
func otherItemsMorphsInPlaceAndBackRestoresTheSameFolder(nested: Bool) async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let folder = nested ? root.appending(path: "Studio", directoryHint: .isDirectory) : root
    defer { try? FileManager.default.removeItem(at: root) }
    for rank in 1...36 {
        let child = folder.appending(path: "Archive \(rank)")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        try Data(repeating: 5, count: (37 - rank) * 4096).write(to: child.appending(path: "file.bin"))
    }
    let model = AtlasModel()
    model.metric = .logical
    model.start(Location(title: "Projects", url: root, icon: "folder", usage: nil))
    try #require(await waitUntilOrFalse { model.verified })
    if nested {
        model.open(try #require(model.orderedItems.first))
        try #require(await waitUntilOrFalse { model.currentURL == folder && model.verified })
    }
    let result = try #require(model.result)
    let navigation = model.navigationTransition
    let map = ScanWorkspace(model: model, result: result, orderedItems: model.orderedItems,
                            selection: nil, scope: folder, display: .treemap, completedRefresh: nil)
    let host = NSHostingView(rootView: map)
    let frame = CGRect(x: 80, y: 80, width: nested ? 1020 : 1210, height: 650)
    let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentView = host
    window.orderBack(nil)
    defer { window.contentView = nil; window.close() }
    host.layoutSubtreeIfNeeded()
    let stage = try #require(treemapStage(in: host))
    let tiles = (stage.contentContainer.sublayers ?? []).filter { $0.sublayers?.first is CAGradientLayer }
    let stack = try #require(tiles.last)
    let rects = tiles.map(\.frame)
    let point = stage.convert(CGPoint(x: stack.frame.midX, y: stack.frame.midY), to: nil)
    stage.mouseDown(with: try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
        timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
    let members = try #require(model.otherItemNames)
    #expect(members.count == model.orderedItems.count - tiles.count + 1)
    #expect(model.backDestination == folder)
    try #require(await waitUntilOrFalse { stage.contentContainer.opacity == 0 })
    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        #expect(tiles.allSatisfy { $0.animation(forKey: "treemap.listMorph") != nil })
    }
    try #require(await waitUntilOrFalse { firstSubview(ofType: NSTableView.self, in: host) != nil })
    let list = try #require(firstSubview(ofType: NSTableView.self, in: host))
    #expect(list.numberOfRows == members.count)
    try #require(await waitUntilOrFalse { stack.animation(forKey: "treemap.listMorph") == nil })
    let viewport = try #require(firstSubview(ofType: OtherItemsRowAnchor.Anchor.self, in: list)?.viewport)
    let visible = Int(ceil(list.visibleRect.height / OtherItemsList.rowHeight))
    try #require(await waitUntilOrFalse { viewport.visibleEnd == visible })
    #expect(visible < members.count)
    list.scroll(NSPoint(x: 0, y: 3 * OtherItemsList.rowHeight))
    try #require(await waitUntilOrFalse { viewport.visibleEnd == visible + 3 })
    list.scrollRowToVisible(list.numberOfRows - 1)
    try #require(await waitUntilOrFalse { viewport.visibleEnd == members.count })
    list.scrollRowToVisible(0)
    try #require(await waitUntilOrFalse { viewport.visibleEnd == visible })
    list.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    try #require(await waitUntilOrFalse { model.selection != nil })
    let selected = try #require(model.selection)
    #expect(selected == model.orderedItems.first { members.contains(result.nodes[$0].name) })
    #expect(model.showingOtherItems)
    model.goUp()
    try #require(await waitUntilOrFalse { stage.contentContainer.opacity == 1 })
    #expect(!model.showingOtherItems)
    #expect(model.currentURL == folder)
    #expect(model.backDestination == (nested ? root : nil))
    #expect(model.navigationTransition == navigation)
    #expect(tiles.map(\.frame) == rects)
    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        #expect(stack.animation(forKey: "treemap.listMorph") != nil)
    }
    if nested {
        model.goUp()
        try #require(await waitUntilOrFalse { model.currentURL == root })
    }
}

@MainActor
@Test func treemapAndInspectorTextLayersSuppressImplicitAnimationsAndAvoidRedundantRedraws() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let alpha = root.appending(path: "Alpha", directoryHint: .isDirectory)
    let beta = root.appending(path: "Beta", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: alpha, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: beta, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try Data(repeating: 1, count: 65536).write(to: alpha.appending(path: "a.bin"))
    try Data(repeating: 2, count: 16384).write(to: beta.appending(path: "b.bin"))

    let model = AtlasModel()
    model.metric = .logical
    model.scan(url: root)
    try await waitUntil { model.verified }
    let initial = try #require(model.result)
    let scope = try #require(model.presentedURL ?? model.currentURL)

    func makeMap(_ scan: ScanResult) -> MapView {
        MapView(model: model, result: scan, indices: scan.nodes[0].children, selection: nil, scope: scope)
    }
    let mapHost = NSHostingView(rootView: makeMap(initial))
    let window = NSWindow(
        contentRect: NSRect(x: 100, y: 100, width: 720, height: 420),
        styleMask: [.titled, .closable],
        backing: .buffered,
        defer: false
    )
    window.isReleasedWhenClosed = false
    window.contentView = mapHost
    window.appearance = NSAppearance(named: .darkAqua)
    window.orderBack(nil)
    defer {
        window.contentView = nil
        window.close()
    }
    mapHost.frame = NSRect(x: 0, y: 0, width: 720, height: 420)
    mapHost.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    CATransaction.flush()
    try await Task.sleep(for: .milliseconds(50))

    let stage = try #require(treemapStage(in: mapHost))
    let tiles = try #require(stage.contentContainer.sublayers?.filter { $0.sublayers?.first is CAGradientLayer })
    let alphaTile = try #require(tiles.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height })
    let labelLayer = try #require(alphaTile.sublayers?.first { !($0 is CAGradientLayer) })
    let iconLayer = try #require(labelLayer.sublayers?.first)
    let textLayer = try #require(labelLayer.sublayers?.last)

    for layer in [alphaTile, labelLayer, iconLayer, textLayer] {
        #expect(layer.action(forKey: "contents") is NSNull)
        #expect(layer.action(forKey: "bounds") is NSNull)
        #expect(layer.action(forKey: "position") is NSNull)
    }

    let initialBounds = textLayer.bounds
    let initialContents = textLayer.contents as AnyObject?
    // Growing Alpha's width moderately while keeping its text unchanged should keep textLayer bounds
    // and cached contents intact without triggering implicit Core Animation "contents" crossfades.
    model.scanning = true
    mapHost.frame = NSRect(x: 0, y: 0, width: 760, height: 420)
    mapHost.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    CATransaction.flush()
    #expect(textLayer.bounds == initialBounds)
    #expect((textLayer.contents as AnyObject?) === initialContents)
    #expect(textLayer.animation(forKey: "contents") == nil)

    try Data(repeating: 3, count: 131072).write(to: alpha.appending(path: "a.bin"))
    let updated = try await DiskScanner.scanFolder(root)
    CATransaction.begin()
    CATransaction.setDisableActions(false)
    mapHost.rootView = makeMap(updated)
    mapHost.layoutSubtreeIfNeeded()
    CATransaction.commit()
    window.displayIfNeeded()
    CATransaction.flush()
    #expect(textLayer.animation(forKey: "contents") == nil)
    #expect(textLayer.animation(forKey: "bounds") == nil)

    // Verify InspectorRowLayer suppresses implicit "contents" animations and skips redundant redraws.
    let inspector = InspectorTableView(
        model: model,
        result: updated,
        rows: updated.nodes[0].children,
        scope: scope,
        selection: nil,
        layout: nil,
        onSelect: { _ in },
        onOpen: { _ in }
    )
    let inspectorHost = NSHostingView(rootView: inspector)
    inspectorHost.frame = NSRect(x: 0, y: 0, width: 286, height: 300)
    window.contentView = inspectorHost
    inspectorHost.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    CATransaction.flush()
    try await Task.sleep(for: .milliseconds(50))

    let docView = try #require(firstSubview(ofType: InspectorDocumentView.self, in: inspectorHost))
    let rowLayer = try #require(docView.layer?.sublayers?.first)
    let rowContents = rowLayer.contents as AnyObject?
    #expect(rowLayer.action(forKey: "contents") is NSNull)
    #expect(rowLayer.animation(forKey: "contents") == nil)

    // Reapplying the exact same scan result should preserve the existing row backing store.
    inspectorHost.rootView = InspectorTableView(
        model: model,
        result: updated,
        rows: updated.nodes[0].children,
        scope: scope,
        selection: nil,
        layout: nil,
        onSelect: { _ in },
        onOpen: { _ in }
    )
    inspectorHost.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    CATransaction.flush()
    #expect((rowLayer.contents as AnyObject?) === rowContents)
    #expect(rowLayer.animation(forKey: "contents") == nil)

    // Updating the row size inside an active Core Animation transaction should redraw without crossfade.
    try Data(repeating: 4, count: 262144).write(to: alpha.appending(path: "a.bin"))
    let finalScan = try await DiskScanner.scanFolder(root)
    CATransaction.begin()
    CATransaction.setDisableActions(false)
    inspectorHost.rootView = InspectorTableView(
        model: model,
        result: finalScan,
        rows: finalScan.nodes[0].children,
        scope: scope,
        selection: nil,
        layout: nil,
        onSelect: { _ in },
        onOpen: { _ in }
    )
    inspectorHost.layoutSubtreeIfNeeded()
    CATransaction.commit()
    window.displayIfNeeded()
    CATransaction.flush()
    #expect(rowLayer.animation(forKey: "contents") == nil)

    // Verify Sunburst layers also suppress implicit Core Animation actions.
    let sunburstLayout = SunburstLayout(scan: finalScan, orderedItems: finalScan.nodes[0].children,
                                        hierarchy: nil, metric: .logical, volumeUsed: nil)
    let sunburstHost = NSHostingView(rootView: SunburstView(
        model: model, layout: sunburstLayout, totalLabel: "File size",
        waiting: false, selection: nil, select: { _ in }, open: { _, _ in }
    ))
    sunburstHost.frame = NSRect(x: 0, y: 0, width: 480, height: 420)
    window.contentView = sunburstHost
    CATransaction.begin()
    CATransaction.setDisableActions(false)
    sunburstHost.layoutSubtreeIfNeeded()
    CATransaction.commit()
    window.displayIfNeeded()
    CATransaction.flush()
    let sunburstStage = try #require(treemapStage(in: sunburstHost))
    let arcsLayer = try #require(sunburstStage.contentContainer.sublayers?.first)
    #expect(arcsLayer.action(forKey: "contents") is NSNull)
    #expect(arcsLayer.animation(forKey: "contents") == nil)
}

@MainActor
@Test func inspectorShareBarUpdatesWithoutRedrawingRowText() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let alpha = root.appending(path: "Alpha.bin")
    let beta = root.appending(path: "Beta.bin")
    try Data(repeating: 1, count: 65536).write(to: alpha)
    try Data(repeating: 2, count: 16384).write(to: beta)
    let initial = try await DiskScanner.scanFolder(root)
    try Data(repeating: 2, count: 32768).write(to: beta)
    let updated = try await DiskScanner.scanFolder(root)
    try Data(repeating: 1, count: 98304).write(to: alpha)
    let resizedFile = try await DiskScanner.scanFolder(root)

    let scroll = InspectorScrollView()
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 286, height: 300),
        styleMask: [.titled, .closable],
        backing: .buffered,
        defer: false
    )
    window.isReleasedWhenClosed = false
    window.contentView = scroll
    window.orderBack(nil)
    defer {
        window.contentView = nil
        window.close()
    }
    scroll.layoutSubtreeIfNeeded()
    let doc = scroll.documentListView
    let viewportWidth = scroll.contentSize.width
    let initialAlpha = try #require(initial.nodes[0].children.first { initial.nodes[$0].name == "Alpha.bin" })
    let layout = SunburstLayout(scan: initial, orderedItems: [initialAlpha], hierarchy: nil,
                                metric: .logical, volumeUsed: nil)

    func update(_ scan: ScanResult, itemName: String = "Alpha.bin", showingListing: Bool = false, width: CGFloat) throws {
        let itemIndex = try #require(scan.nodes[0].children.first { scan.nodes[$0].name == itemName })
        doc.setData(result: scan, rows: [itemIndex], layout: layout, metric: .logical, scanning: true,
                    showingListing: showingListing, collected: [], selectedRow: nil, viewportWidth: width)
        doc.layoutVisibleRows(forceReconfigure: true)
    }

    try update(initial, width: viewportWidth)
    let row = try #require(doc.layer?.sublayers?.first)
    let bars = try #require(row.sublayers)
    #expect(bars.count == 2)
    let track = try #require(bars.first)
    let fill = try #require(bars.last)
    let trackY = row.contentsAreFlipped() ? InspectorDocumentView.rowHeight - 6 : 4
    #expect(track.frame == CGRect(x: 44, y: trackY, width: viewportWidth - 70, height: 2))
    #expect(fill.action(forKey: "bounds") is NSNull)
    #expect(fill.animationKeys()?.isEmpty ?? true)
    row.displayIfNeeded()
    CATransaction.flush()
    let initialContents = try #require(row.contents as AnyObject?)
    let initialWidth = fill.bounds.width

    try update(updated, width: viewportWidth)
    #expect(!row.needsDisplay())
    CATransaction.flush()
    #expect((row.contents as AnyObject?) === initialContents)
    #expect(fill.bounds.width < initialWidth)
    let scale = row.contentsScale
    let alphaIndex = try #require(updated.nodes[0].children.first { updated.nodes[$0].name == "Alpha.bin" })
    let share = CGFloat(updated.nodes[alphaIndex].logical) / CGFloat(updated.nodes[0].logical)
    let expectedWidth: CGFloat = ((viewportWidth - 70) * share * scale).rounded() / scale
    #expect(abs(fill.bounds.width - expectedWidth) < 0.001)

    doc.syncWidth(viewportWidth + 24)
    #expect(track.bounds.width == viewportWidth + 24 - 70)
    let expectedResizedWidth: CGFloat = ((viewportWidth + 24 - 70) * share * scale).rounded() / scale
    #expect(abs(fill.bounds.width - expectedResizedWidth) < 0.001)
    #expect(fill.animationKeys()?.isEmpty ?? true)

    try update(updated, showingListing: true, width: viewportWidth + 24)
    #expect(track.isHidden)
    #expect(fill.isHidden)
    #expect(fill.bounds.width == 0)
    #expect(fill.animationKeys()?.isEmpty ?? true)

    try update(updated, width: viewportWidth + 24)
    #expect(!track.isHidden)
    #expect(!fill.isHidden)
    #expect(fill.bounds.width > 0)
    #expect(fill.animationKeys()?.isEmpty ?? true)

    row.displayIfNeeded()
    try update(resizedFile, width: viewportWidth + 24)
    #expect(row.needsDisplay())

    let priorItemWidth = fill.bounds.width
    try update(resizedFile, itemName: "Beta.bin", width: viewportWidth + 24)
    #expect(doc.layer?.sublayers?.first === row)
    #expect(fill.bounds.width < priorItemWidth)
    #expect(fill.animationKeys()?.isEmpty ?? true)
}
