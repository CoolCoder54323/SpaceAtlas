import AppKit
import AtlasCore
import os
import SwiftUI

struct MapView: View {
    let model: AtlasModel
    let result: ScanResult
    let indices: [Int]
    let selection: Int?
    let scope: URL
    // Delivered alongside result so the previous snapshot never consumes this animation.
    var completedRefresh: UUID?

    @Environment(\.collectionFlight) private var collectionFlight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var tourTarget: TourFolderTarget?

    fileprivate enum TileID: Hashable {
        case item(String)
        case unavailable(Int)
        case other
    }

    fileprivate struct Placement: Equatable {
        let id: TileID
        let rect: CGRect
    }

    fileprivate struct Tile {
        let placement: Placement
        let indices: [Int]
        let name: String
        let size: Int64
        let icon: FileGlyph.Source
        let gradient: AtlasRankGradient
        let waiting: Bool

        var id: TileID { placement.id }
        var rect: CGRect { placement.rect }
        var isOther: Bool { id == .other }
        var hasRoomForLabel: Bool { rect.width >= 48 && rect.height >= 26 }
        var share: Double = 0
        var label: String {
            guard !waiting, rect.width >= 168, rect.height >= 120, share >= 0.01 else { return sizeLabel }
            return sizeLabel + "  ·  " + share.formatted(.percent.precision(.fractionLength(0)))
        }
        var sizeLabel: String { waiting ? "Awaiting size" : formatBytes(size) }
    }

    // Hide only staged direct children. Disk totals and the inspector continue
    // to describe the real folder until the user confirms a move to Trash.
    private var excludedNames: Set<String> {
        let flying = collectionFlight?.inFlight ?? [:]
        let staged = model.collection.lazy.map(\.id).filter { flying[$0] == nil }
        let parent = result.rootURL.standardizedFileURL.path
        return Set(model.removedFromMap.union(staged).compactMap {
            $0.deletingLastPathComponent().path == parent ? $0.lastPathComponent : nil
        })
    }

    var body: some View {
        let excluded = excludedNames
        TreemapStageRepresentable(
            model: model,
            result: result,
            indices: indices,
            selection: selection,
            scope: scope,
            collectionIDs: model.collection.map(\.id),
            excludedNames: excluded,
            completedRefresh: completedRefresh,
            collectionFlight: collectionFlight,
            showingOtherItems: model.showingOtherItems,
            hintFolder: model.tour.targetsFolder && model.isAtRoot,
            tourTarget: $tourTarget
        )
        .allowsHitTesting(!model.showingOtherItems && !model.tour.guidingMap)
        .accessibilityHidden(model.showingOtherItems || model.tour.guidingMap)
        .overlay {
            if model.tour.targetsFolder, model.isAtRoot, let tourTarget {
                TourFolderSpotlight(target: tourTarget, pinned: model.tour.step == .pinned)
            }
        }
        .onChange(of: tourTarget?.name) { _, name in model.tour.targetFolder(name) }
        .overlay {
            ZStack {
                if let names = model.otherItemNames {
                    OtherItemsList(model: model, result: result, rows: indices.filter {
                        let name = result.nodes[$0].name
                        return names.contains(name) && !excluded.contains(name)
                    }, selection: selection, metric: model.metric, activeIndex: activeIndex)
                    .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.24)
                .delay(model.showingOtherItems ? 0.14 : 0), value: model.showingOtherItems)
        }
        .padding(7)
        .onChange(of: completedRefresh) { model.otherItemNames = nil }
        .onDisappear {
            model.pendingRemoval = nil
            model.otherItemNames = nil
        }
    }

    private func activeIndex(_ index: Int) -> Int? {
        guard let current = model.result, current.rootURL == result.rootURL,
              result.nodes.indices.contains(index) else { return nil }
        let item = result.nodes[index]
        if current.nodes.indices.contains(index), current.nodes[index].name == item.name { return index }
        return current.nodes[0].children.first { current.nodes[$0].name == item.name }
    }
}

private struct TreemapStageRepresentable: NSViewRepresentable {
    let model: AtlasModel
    let result: ScanResult
    let indices: [Int]
    let selection: Int?
    let scope: URL
    let collectionIDs: [URL]
    let excludedNames: Set<String>
    let completedRefresh: UUID?
    let collectionFlight: CollectionFlightCoordinator?
    let showingOtherItems: Bool
    let hintFolder: Bool
    @Binding var tourTarget: TourFolderTarget?

    func makeNSView(context: Context) -> TreemapStageView {
        let view = TreemapStageView(model: model, result: result, indices: indices, selection: selection, scope: scope)
        view.collectionFlight = collectionFlight
        return view
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: TreemapStageView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    func updateNSView(_ view: TreemapStageView, context: Context) {
        view.collectionFlight = collectionFlight
        view.hintFolder = hintFolder
        view.publishTarget = { tourTarget = $0 }
        view.apply(model: model, result: result, indices: indices, selection: selection, scope: scope,
                   collectionIDs: collectionIDs, excludedNames: excludedNames, completedRefresh: completedRefresh,
                    showingOtherItems: showingOtherItems)
    }
}

private struct TreemapLayoutKey: Equatable {
    let scope: URL
    let size: CGSize
    let itemCount: Int
    let rootAllocated: Int64
    let rootLogical: Int64
    let metric: SizeMetric
    let scanning: Bool
    let showingListing: Bool
    let showingPreviousResult: Bool
    let estimatedBucket: Int
    let snapshotDuration: TimeInterval
    let excludedNames: Set<String>
    let completedRefresh: UUID?
}

@MainActor
private final class TreemapStageView: StageTransitionHost {
    var model: AtlasModel
    var result: ScanResult
    var indices: [Int]
    var selection: Int?
    var scope: URL

    private var showingOtherItems = false
    weak var collectionFlight: CollectionFlightCoordinator?

    private enum TrashButtonState: Equatable {
        case hidden
        case ready(hovered: Bool)
        case confirming(hoveredConfirm: Bool, hoveredCancel: Bool, showCancel: Bool, expandedWidth: CGFloat)
        case collected
    }

    private var lastKey: TreemapLayoutKey?
    private var lastCollectionIDs: [URL] = []
    private var excludedNames = Set<String>()
    private var completedRefresh: UUID?
    private var lastSize: CGSize = .zero
    private var previousScope: URL?
    // Observation can publish the transition before SwiftUI hands us the new result.
    // Consume it only when the represented folder actually changes.
    private var sceneGeneration = 0
    var hintFolder = false
    var publishTarget: ((TourFolderTarget?) -> Void)?
    private var tourTile: MapView.Placement?
    private var visibleTiles: [MapView.TileID] = []
    private var tiles: [MapView.Tile] = []
    private var mappedWidth: CGFloat = 0
    private var waiting = false
    private var lastHoveredID: MapView.TileID?
    // Keep hover out of moving coordinate systems. A replacement scene
    // starts its own clock, and live scan reflows extend the quiet interval.
    private let light = CAGradientLayer()
    private var pointer: CGPoint?
    private var resumeHover: Task<Void, Never>?
    private var motionEnd: CFTimeInterval = 0
    private var spotlightPaused: Bool { CACurrentMediaTime() < motionEnd }

    private func suspendSpotlight(for duration: CFTimeInterval, replacing: Bool = false) {
        let end = CACurrentMediaTime() + duration + 1.0 / 60
        motionEnd = replacing ? end : max(motionEnd, end)
        clearHover(fade: !replacing && lastHoveredID == nil)
        scheduleHover()
    }

    private func scheduleHover() {
        guard pointer != nil, resumeHover == nil else { return }
        let delay = max(0, motionEnd - CACurrentMediaTime())
        resumeHover = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self else { return }
            resumeHover = nil
            if let pointer { trackPointer(pointer) }
        }
    }

    private func forgetPointer() {
        pointer = nil
        resumeHover?.cancel()
        resumeHover = nil
    }

    private var revealedTileID: MapView.TileID?
    private var revealPoint: CGPoint?
    private var currentPeekRequest: FolderPeekRequest?
    private var currentPeekListing: FolderPeekListing?
    private var peekTask: Task<Void, Never>?

    private var tileLayers: [MapView.TileID: TreemapTileLayer] = [:]
    private var remainingLayer: TreemapRemainingLayer?
    private var emptyLayer: StageEmptyLayer?
    private var activeSelectionLayer: CALayer
    private let hoverBorderLayer: CALayer
    private weak var spotlightTileLayer: TreemapTileLayer?
    private var spotlightBackdrop: SpotlightBackdrop?
    private var fadingBackdrops: [SpotlightBackdropView] = []
    private let spotlightLabels = TreemapStageOverlay(zPosition: TreemapOverlayDepth.label)
    private let hoverControlsOverlay = TreemapStageOverlay(zPosition: TreemapOverlayDepth.hoverControls)
    private let flightOverlay = TreemapStageOverlay(zPosition: TreemapOverlayDepth.flight)
    private var elevatedLabels: Set<TreemapTileLayer> = []
    private let expandArrow = CALayer()
    private let expandIcon = CALayer()
    private let hoverControlsContainer = CALayer()
    private let trashButtonLayer = CALayer()
    private let trashConfirmFillLayer = CALayer()
    private let trashIconSublayer = CALayer()
    private let trashConfirmTextLayer = CALayer()
    private let trashCancelDividerLayer = CALayer()
    private let trashCancelButtonLayer = CALayer()
    private let trashCancelIconLayer = CALayer()
    private let trashIconNormal: CGImage?
    private let trashIconHover: CGImage?
    private let trashIconCollected: CGImage?
    private let trashCancelIcon: CGImage?
    private var removeTextCG: CGImage?
    private var removeTextSize: CGSize = .zero
    private var trashButtonState: TrashButtonState = .hidden
    private var expandHitRect: CGRect = .zero
    private var trashTileHitRect: CGRect = .zero
    private var trashCancelHitRect: CGRect = .zero
    private var pendingTrashID: MapView.TileID?
    private var activeStageFlights: [CALayer] = []
    private final class Preview {
        let host: TilePreviewHost
        let tileID: MapView.TileID
        let request: FolderPeekRequest?

        init(host: TilePreviewHost, tileID: MapView.TileID, request: FolderPeekRequest?) {
            self.host = host
            self.tileID = tileID
            self.request = request
        }

        func matches(_ id: MapView.TileID, request: FolderPeekRequest?) -> Bool {
            tileID == id && self.request == request
        }
    }

    private final class SpotlightBackdrop {
        let view: SpotlightBackdropView
        let tileID: MapView.TileID
        let request: FolderPeekRequest?
        var sizeLabel: String
        var metric: SizeMetric
        var orderedIndices: [Int]

        init(view: SpotlightBackdropView, tileID: MapView.TileID, request: FolderPeekRequest?,
             sizeLabel: String, metric: SizeMetric, orderedIndices: [Int]) {
            self.view = view
            self.tileID = tileID
            self.request = request
            self.sizeLabel = sizeLabel
            self.metric = metric
            self.orderedIndices = orderedIndices
        }

        func matches(_ id: MapView.TileID, request: FolderPeekRequest?) -> Bool {
            tileID == id && self.request == request
        }
    }

    private var hoverListing: FolderPeekListing?
    private var preview: Preview?
    private var fadingPreview: Preview?
    private var hoverRequest: FolderPeekRequest?
    private var hoverTask: Task<Void, Never>?
    private let menuHandler = AtlasItemMenuHandler()
    private let otherButton = NSButton(title: "", target: nil, action: nil)
    private var otherButtonTile: MapView.Tile?
    private var cachedAccessibility: [NSAccessibilityElement]?

    init(model: AtlasModel, result: ScanResult, indices: [Int], selection: Int?, scope: URL) {
        self.model = model
        self.result = result
        self.indices = indices
        self.selection = selection
        self.scope = scope
        self.activeSelectionLayer = Self.makeSelectionBorderLayer()
        self.hoverBorderLayer = Self.makeHoverBorderLayer()
        self.trashIconNormal = AtlasItemMenuHandler.tintedSymbolImage(
            named: "trash",
            pointSize: 26,
            weight: .semibold,
            color: AtlasColor.nsColor(rgb: 0xFF8070)
        )?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        self.trashIconHover = AtlasItemMenuHandler.tintedSymbolImage(
            named: "trash.fill",
            pointSize: 26,
            weight: .semibold,
            color: AtlasColor.nsColor(rgb: 0xFF9F92)
        )?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        self.trashIconCollected = AtlasItemMenuHandler.tintedSymbolImage(
            named: "checkmark",
            pointSize: 26,
            weight: .semibold,
            color: AtlasColor.goldNS
        )?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        self.trashCancelIcon = AtlasItemMenuHandler.tintedSymbolImage(
            named: "xmark",
            pointSize: 9.5,
            weight: .bold,
            color: AtlasColor.ivoryNS.withAlphaComponent(0.9)
        )?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        super.init(frame: .zero)

        let arrow = AtlasItemMenuHandler.tintedSymbolImage(named: "arrow.down.left.and.arrow.up.right",
                                                          pointSize: 26, weight: .semibold, color: AtlasColor.goldNS)
        expandArrow.name = "expandButton"
        expandArrow.borderWidth = 1
        expandIcon.contents = arrow?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        expandIcon.contentsGravity = .resizeAspect
        expandIcon.contentsScale = backingScale
        expandArrow.addSublayer(expandIcon)
        layer?.addSublayer(hoverBorderLayer)

        trashButtonLayer.name = "trashButton"
        trashButtonLayer.anchorPoint = CGPoint(x: 0, y: 0.5)
        trashButtonLayer.masksToBounds = true
        trashButtonLayer.cornerRadius = 5
        trashButtonLayer.borderWidth = 1
        trashButtonLayer.contentsScale = backingScale

        trashConfirmFillLayer.name = "trashConfirmFill"
        trashButtonLayer.addSublayer(trashConfirmFillLayer)

        trashIconSublayer.name = "trashIcon"
        trashIconSublayer.contentsGravity = .resizeAspect
        trashIconSublayer.contentsScale = backingScale
        trashButtonLayer.addSublayer(trashIconSublayer)

        trashConfirmTextLayer.name = "trashConfirmLabel"
        trashConfirmTextLayer.contentsGravity = .resizeAspect
        trashConfirmTextLayer.opacity = 0
        trashButtonLayer.addSublayer(trashConfirmTextLayer)

        trashCancelDividerLayer.backgroundColor = NSColor.white.withAlphaComponent(0.18).cgColor
        trashCancelDividerLayer.opacity = 0
        trashButtonLayer.addSublayer(trashCancelDividerLayer)

        trashCancelButtonLayer.name = "trashCancel"
        trashCancelButtonLayer.opacity = 0
        trashCancelIconLayer.contents = trashCancelIcon
        trashCancelIconLayer.contentsGravity = .resizeAspect
        trashCancelIconLayer.contentsScale = backingScale
        trashCancelButtonLayer.addSublayer(trashCancelIconLayer)
        trashButtonLayer.addSublayer(trashCancelButtonLayer)

        rebuildConfirmTextImage()

        hoverControlsContainer.masksToBounds = false
        hoverControlsContainer.isHidden = true
        hoverControlsContainer.addSublayer(trashButtonLayer)
        hoverControlsContainer.addSublayer(expandArrow)
        hoverControlsOverlay.layer?.addSublayer(hoverControlsContainer)

        // Add light above the live content without punching a hole in the tile.
        light.type = .radial
        light.colors = [AtlasColor.goldNS.withAlphaComponent(0.17).cgColor,
                        AtlasColor.goldNS.withAlphaComponent(0).cgColor]
        light.zPosition = TreemapOverlayDepth.glow
        light.cornerRadius = 6
        light.masksToBounds = true
        light.opacity = 0
        light.isHidden = true
        layer?.addSublayer(light)

        otherButton.target = self
        otherButton.action = #selector(otherButtonPressed)
        otherButton.isBordered = false
        otherButton.wantsLayer = true
        otherButton.layer?.backgroundColor = AtlasColor.railNS.cgColor
        otherButton.layer?.cornerRadius = 6
        otherButton.layer?.borderWidth = 1
        otherButton.layer?.borderColor = NSColor.white.withAlphaComponent(0.12).cgColor
        otherButton.font = .systemFont(ofSize: 12, weight: .medium)
        otherButton.contentTintColor = AtlasColor.ivoryNS
        otherButton.setAccessibilityIdentifier("otherMapItems")
        otherButton.isHidden = true
        addSubview(otherButton)
        addSubview(spotlightLabels)
        addSubview(hoverControlsOverlay)
        addSubview(flightOverlay)
    }

    override func stageBoundsDidChange() {
        cachedAccessibility = nil
        renderCurrentState(forceLayout: true)
    }

    override func stageBackingScaleDidChange() {
        updateContentContainerScale()
        expandIcon.contentsScale = backingScale
        trashButtonLayer.contentsScale = backingScale
        trashIconSublayer.contentsScale = backingScale
        trashCancelIconLayer.contentsScale = backingScale
        rebuildConfirmTextImage()
        for tileLayer in tileLayers.values {
            tileLayer.updateScale(backingScale)
        }
        remainingLayer?.updateScale(backingScale)
        emptyLayer?.contentsScale = backingScale
        emptyLayer?.setNeedsDisplay()
        if model.scanningCurrentFolder {
            renderCurrentState(forceLayout: true, allowTileAnimation: false)
        }
    }

    private func rebuildConfirmTextImage() {
        let font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        let color = AtlasColor.nsColor(rgb: 0xFFEAE7)
        let attr = NSAttributedString(string: "Remove", attributes: [.font: font, .foregroundColor: color])
        let size = attr.size()
        let pixelW = max(1, Int(ceil(size.width * backingScale)))
        let pixelH = max(1, Int(ceil(size.height * backingScale)))
        guard let ctx = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return }
        ctx.scaleBy(x: backingScale, y: backingScale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        attr.draw(at: .zero)
        NSGraphicsContext.restoreGraphicsState()
        removeTextCG = ctx.makeImage()
        removeTextSize = CGSize(width: ceil(size.width), height: ceil(size.height))
        trashConfirmTextLayer.contents = removeTextCG
        trashConfirmTextLayer.contentsScale = backingScale
    }

    func apply(model: AtlasModel, result: ScanResult, indices: [Int], selection: Int?, scope: URL,
               collectionIDs: [URL], excludedNames: Set<String>, completedRefresh: UUID?, showingOtherItems: Bool) {
        let scopeChanged = self.scope != scope
        let listChanged = self.showingOtherItems != showingOtherItems
        self.showingOtherItems = showingOtherItems
        let previousSelection = self.selection
        let collectionChanged = lastCollectionIDs != collectionIDs
        lastCollectionIDs = collectionIDs
        self.excludedNames = excludedNames
        self.completedRefresh = completedRefresh
        self.model = model
        self.result = result
        self.indices = indices
        self.selection = selection
        if scopeChanged {
            forgetPointer()
            motionEnd = 0
            sceneGeneration += 1
            previousScope = lastKey?.scope ?? self.scope
        }
        self.scope = scope

        if scopeChanged {
            clearHover()
            clearReveal()
        }

        let needsRender = lastKey != currentLayoutKey() || scopeChanged
        if needsRender {
            renderCurrentState(forceLayout: false)
        } else if previousSelection != selection || collectionChanged || listChanged {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            updateSelectionBorder(in: activeSelectionLayer)
            updateSpotlight(refreshContents: false)
            CATransaction.commit()
            if previousSelection != selection { refreshRevealAfterUpdate() }
        }
        if listChanged {
            transitionOtherItems(opening: showingOtherItems, animated: !scopeChanged)
        }
        updateTourHint()
    }

    // Publish the actual AppKit placement after layout. Keep the same folder
    // through rank changes, and resolve its live index again at click time.
    private func updateTourHint() {
        guard hintFolder || tourTile != nil else { return }
        let candidates = hintFolder ? tiles.filter { tile in
            guard !tile.isOther, tile.rect.width >= 96, tile.rect.height >= 80,
                  let index = tile.indices.first else { return false }
            let item = result.nodes[index]
            return item.kind == .directory && item.identity != nil
        } : []
        let previous = candidates.first { $0.id == tourTile?.id }
        let keep = model.tour.step == .pinned || (previous?.rect.width ?? 0) >= 190 && (previous?.rect.height ?? 0) >= 152
        let target = (keep ? previous : nil) ?? candidates.max {
            $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height
        }
        guard target?.placement != tourTile else { return }
        tourTile = target?.placement
        let next = target.map { tile in
            TourFolderTarget(name: tile.name, rect: tile.rect) { [weak self] in
                guard let self, model.tour.targetsFolder, model.isAtRoot, tourTile?.id == tile.id,
                      let current = tiles.first(where: { $0.id == tile.id }) else { return }
                let point = CGPoint(x: current.rect.midX, y: current.rect.midY)
                forgetPointer()
                activateTile(current, at: point)
                model.tour.pinFolder()
            }
        }
        Task { @MainActor [weak self] in
            guard let self, tourTile == target?.placement else { return }
            publishTarget?(next)
        }
    }

    private func currentLayoutKey() -> TreemapLayoutKey {
        let scanningHere = model.scanningCurrentFolder && !model.tour.isScanPaused
        let bucket = scanningHere ? model.estimatedScanFraction.map { Int(($0 * 200).rounded()) } ?? -1 : -1
        return TreemapLayoutKey(
            scope: scope,
            size: bounds.size,
            itemCount: indices.count,
            rootAllocated: result.nodes.first?.allocated ?? 0,
            rootLogical: result.nodes.first?.logical ?? 0,
            metric: model.metric,
            scanning: scanningHere,
            showingListing: model.showingListing,
            showingPreviousResult: model.showingPreviousResult,
            estimatedBucket: bucket,
            snapshotDuration: result.duration,
            excludedNames: excludedNames,
            completedRefresh: completedRefresh
        )
    }

    private func renderCurrentState(forceLayout: Bool, allowTileAnimation: Bool = true) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let key = currentLayoutKey()
        let firstLayout = lastKey == nil
        let boundsChanged = lastSize != key.size
        lastSize = key.size
        let keyChanged = forceLayout || lastKey != key
        let sameFolder = lastKey?.scope == key.scope
        let repopulate = completedRefresh != nil && lastKey?.completedRefresh != completedRefresh
            && (sameFolder || (firstLayout && model.finishingScan && model.scanID == completedRefresh))
        let reflowCollection = sameFolder && lastKey?.excludedNames != excludedNames
        let animateTiles = allowTileAnimation && !model.tour.isScanPaused && keyChanged && !boundsChanged && sameFolder && !repopulate
        if repopulate { sceneGeneration += 1 }
        if repopulate || reflowCollection {
            forgetPointer()
            clearHover()
            clearReveal()
            if reflowCollection && !repopulate {
                let removed = excludedNames.subtracting(lastKey?.excludedNames ?? [])
                for name in removed {
                    tileLayers.removeValue(forKey: .item(name))?.popIntoCollection(in: flightOverlay.layer)
                }
            }
        }
        if keyChanged {
            if !sameFolder || repopulate || reflowCollection {
                visibleTiles.removeAll(keepingCapacity: true)
            }
            let resolved = computeLayout(in: bounds, preferred: visibleTiles)
            lastKey = key
            tiles = resolved.tiles
            mappedWidth = resolved.mappedWidth
            waiting = resolved.waiting
            visibleTiles = tiles.filter { !$0.isOther }.map(\.id)
            cachedAccessibility = nil
            updateOtherButton()
        }

        let nav = model.navigationTransition
        var sourceRect = nav.sourceRect
        if nav.direction == .backward, sourceRect == nil, let previousScope {
            let parent = scope.pathComponents
            let child = previousScope.pathComponents
            if child.starts(with: parent), child.count > parent.count,
               let tile = tiles.first(where: { !$0.isOther && $0.name == child[parent.count] }) {
                sourceRect = normalizedRect(for: tile.rect, in: bounds)
            }
        }
        previousScope = nil
        synchronizeScene(
            generation: sceneGeneration,
            direction: nav.direction,
            anchor: nav.anchor,
            hasContent: true,
            morph: { [weak self] outgoing, incoming in
                if repopulate {
                    MapEffects.retire(outgoing)
                    return
                }
                self?.morphTiles(from: outgoing, into: incoming, direction: nav.direction,
                                 sourceRect: sourceRect, anchor: nav.anchor)
            },
            build: { [weak self] container in
                guard let self else { return }
                self.buildScene(in: container)
                if firstLayout && key.scanning && !self.tiles.isEmpty && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                    self.suspendSpotlight(for: TreemapMotion.entranceTime(self.tiles.count - 1))
                    for (index, tile) in self.tiles.enumerated() {
                        self.tileLayers[tile.id]?.animateEntrance(rank: index)
                    }
                }
            },
            updateInPlace: { [weak self] container in
                guard let self else { return }
                self.updateSceneInPlace(in: container, animateTiles: animateTiles)
            }
        )

        if repopulate, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            suspendSpotlight(for: MapEffects.refreshDuration, replacing: true)
            for tile in tiles {
                tileLayers[tile.id]?.repopulate(in: bounds)
            }
        }
        if lastHoveredID != nil && !tiles.contains(where: { $0.id == lastHoveredID }) {
            clearHover()
        }
        refreshRevealAfterUpdate()
        updateTourHint()
    }

    private func buildScene(in container: CALayer) {
        tileLayers.removeAll(keepingCapacity: true)
        remainingLayer = nil
        emptyLayer = nil

        let selectionLayer = Self.makeSelectionBorderLayer()
        activeSelectionLayer = selectionLayer

        if tiles.isEmpty {
            let empty = makeEmptyLayer()
            empty.frame = CGRect(origin: .zero, size: bounds.size)
            container.addSublayer(empty)
            emptyLayer = empty
        } else {
            if mappedWidth < bounds.width {
                let rem = TreemapRemainingLayer(scale: backingScale)
                rem.update(frame: remainingFrame())
                container.addSublayer(rem)
                remainingLayer = rem
            }
            for tile in tiles {
                let layer = TreemapTileLayer(tile: tile, scale: backingScale)
                layer.zPosition = tile.waiting ? 0 : 1
                container.addSublayer(layer)
                tileLayers[tile.id] = layer
            }
        }
        container.addSublayer(selectionLayer)
        updateSelectionBorder(in: selectionLayer)
        updateSpotlight()
    }

    private func transitionOtherItems(opening: Bool, animated: Bool) {
        let move = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        updateOtherButton()
        updateSelectionBorder(in: activeSelectionLayer)
        let container = contentContainer
        let startOpacity = container.presentation()?.opacity ?? container.opacity
        container.opacity = opening ? 0 : 1
        guard move else {
            container.removeAnimation(forKey: "treemap.listFade")
            return
        }

        let duration = TreemapMotion.listMorph
        suspendSpotlight(for: duration, replacing: true)
        // Keep the real partition intact for live scan updates and a reversible Back.
        // The stack becomes the footer and the other surfaces flatten into rows.
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [startOpacity, opening ? startOpacity : Float(1), container.opacity]
        fade.keyTimes = [0, 0.36, 1]
        fade.duration = duration
        container.add(fade, forKey: "treemap.listFade")
        let footer = CGRect(x: 0, y: bounds.maxY - OtherItemsList.footerHeight,
                            width: bounds.width, height: OtherItemsList.footerHeight)
        for (rank, tile) in tiles.enumerated() {
            guard let layer = tileLayers[tile.id] else { continue }
            let row = CGRect(x: 0, y: CGFloat(rank) * OtherItemsList.rowHeight,
                             width: bounds.width, height: OtherItemsList.rowHeight)
            layer.morphToRow(tile.isOther ? footer : row.insetBy(dx: 8, dy: 2), opening: opening)
        }
    }

    private func morphTiles(from outgoing: CALayer, into incoming: CALayer, direction: NavigationDirection,
                            sourceRect: CGRect?, anchor: UnitPoint) {
        let canvas = CGRect(origin: .zero, size: bounds.size)
        let fallback = CGRect(x: (anchor.x - 0.16) * bounds.width, y: (anchor.y - 0.16) * bounds.height,
                              width: 0.32 * bounds.width, height: 0.32 * bounds.height)
        let source = sourceRect?.applying(CGAffineTransform(scaleX: bounds.width, y: bounds.height))
        let seed = (source ?? fallback).intersection(canvas)
        let forward = direction == .forward
        let duration = forward ? TreemapMotion.open : TreemapMotion.close
        suspendSpotlight(for: duration, replacing: true)

        // Move the whole partition through the chosen rectangle. Shared edges
        // stay aligned even when a fresh measurement replaces a child mid-flight.
        let focus = seed.isEmpty ? canvas : seed
        var zoom = CATransform3DMakeTranslation(focus.midX - canvas.midX, focus.midY - canvas.midY, 0)
        zoom = CATransform3DScale(zoom, focus.width / canvas.width, focus.height / canvas.height, 1)
        let detail = forward ? incoming : outgoing
        let parent = forward ? outgoing : incoming
        let curve = CAMediaTimingFunction(controlPoints: 0.20, 0.79, 0.21, 1)
        func move(_ layer: CALayer, from: CATransform3D, to: CATransform3D) {
            let motion = CABasicAnimation(keyPath: "transform")
            motion.fromValue = NSValue(caTransform3D: from)
            motion.toValue = NSValue(caTransform3D: to)
            motion.duration = duration
            motion.timingFunction = curve
            layer.transform = to
            layer.add(motion, forKey: "treemap.zoom")
        }
        if !forward { layer?.insertSublayer(outgoing, above: incoming) }
        let retreat = CATransform3DMakeScale(0.94, 0.94, 1)
        move(parent, from: forward ? outgoing.presentation()?.transform ?? outgoing.transform : retreat,
             to: forward ? retreat : CATransform3DIdentity)
        move(detail, from: forward ? zoom : outgoing.presentation()?.transform ?? outgoing.transform,
             to: forward ? CATransform3DIdentity : zoom)
        let outgoingVisible = outgoing.opacity > 0
        outgoing.opacity = 0
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [outgoing.presentation()?.opacity ?? 1, 0.94, 0]
        fade.keyTimes = [0, forward ? 0.12 : 0.54, 1]
        fade.duration = duration
        if outgoingVisible { outgoing.add(fade, forKey: "treemap.fade") }
        TreemapMotion.animate(incoming, "opacity", from: Float(0), to: Float(1), duration: duration * 0.62)

        // A thin rim traces the moving edge. Only composited properties animate.
        let rim = CALayer()
        rim.frame = canvas
        rim.cornerRadius = 9
        rim.borderColor = AtlasColor.goldNS.cgColor
        rim.borderWidth = 2
        rim.zPosition = 9
        rim.opacity = 0
        detail.addSublayer(rim)
        let glint = CAKeyframeAnimation(keyPath: "opacity")
        glint.values = forward ? [0.95, 0.68, 0] : [0, 0.85, 0]
        glint.duration = duration
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak rim] in rim?.removeFromSuperlayer() }
        rim.add(glint, forKey: "treemap.rim")
        CATransaction.commit()
        for (rank, tile) in (incoming.sublayers ?? []).compactMap({ $0 as? TreemapTileLayer }).enumerated() {
            tile.revealLabel(rank: rank, duration: duration)
        }
    }

    private func updateSceneInPlace(in container: CALayer, animateTiles: Bool) {
        // During hover or a pinned preview, apply a live layout and its aperture
        // together instead of restarting a reflow underneath the pointer.
        let canAnimate = animateTiles && revealedTileID == nil
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            && !(pointer.map { point in
                !model.scanningCurrentFolder || pointerIntersectsTile(at: point)
            } ?? false)
        if canAnimate {
            var quiet: CFTimeInterval = 0
            for (rank, tile) in tiles.enumerated() {
                if let existing = tileLayers[tile.id] {
                    if existing.frame != tile.rect { quiet = max(quiet, TreemapMotion.reflow) }
                } else { quiet = max(quiet, TreemapMotion.entranceTime(rank)) }
            }
            if quiet > 0 { suspendSpotlight(for: quiet) }
        }
        if tiles.isEmpty {
            for (_, tl) in tileLayers {
                tl.cancelIconLoad()
                tl.removeFromSuperlayer()
            }
            tileLayers.removeAll(keepingCapacity: true)
            remainingLayer?.removeFromSuperlayer()
            remainingLayer = nil
            if let emptyLayer {
                emptyLayer.frame = CGRect(origin: .zero, size: bounds.size)
                emptyLayer.update(title: emptyTitle, subtitle: emptySubtitle)
            } else {
                let empty = makeEmptyLayer()
                empty.frame = CGRect(origin: .zero, size: bounds.size)
                container.addSublayer(empty)
                emptyLayer = empty
            }
        } else {
            emptyLayer?.removeFromSuperlayer()
            emptyLayer = nil

            if mappedWidth < bounds.width {
                let remFrame = remainingFrame()
                if let remainingLayer {
                    remainingLayer.update(frame: remFrame, animate: canAnimate)
                } else {
                    let rem = TreemapRemainingLayer(scale: backingScale)
                    rem.update(frame: remFrame)
                    container.insertSublayer(rem, at: 0)
                    remainingLayer = rem
                }
            } else if let remainingLayer {
                if canAnimate {
                    CATransaction.begin()
                    CATransaction.setCompletionBlock { [weak remainingLayer] in
                        remainingLayer?.removeFromSuperlayer()
                    }
                    remainingLayer.update(frame: remainingFrame(), animate: true)
                    CATransaction.commit()
                } else {
                    remainingLayer.removeFromSuperlayer()
                }
                self.remainingLayer = nil
            }

            var nextMap: [MapView.TileID: TreemapTileLayer] = [:]
            for (rank, tile) in tiles.enumerated() {
                if let existing = tileLayers.removeValue(forKey: tile.id) {
                    existing.update(tile: tile, scale: backingScale, animateRect: canAnimate)
                    existing.zPosition = tile.waiting ? 0 : 1
                    nextMap[tile.id] = existing
                } else {
                    let created = TreemapTileLayer(tile: tile, scale: backingScale)
                    created.zPosition = tile.waiting ? 0 : 1
                    container.insertSublayer(created, below: activeSelectionLayer)
                    if canAnimate { created.animateEntrance(rank: rank) }
                    nextMap[tile.id] = created
                }
            }
            for stale in tileLayers.values {
                stale.cancelIconLoad()
                stale.removeFromSuperlayer()
            }
            tileLayers = nextMap
        }

        if activeSelectionLayer.superlayer !== container {
            container.addSublayer(activeSelectionLayer)
        }
        updateSelectionBorder(in: activeSelectionLayer, animate: canAnimate)
        if let pointer, !spotlightPaused {
            let hit = tiles.last { $0.rect.contains(pointer) }
            setHoveredTile(hit)
        }
        updateSpotlight(animate: canAnimate)
    }

    private func remainingFrame() -> CGRect {
        let w = max(0, bounds.width - mappedWidth - 4)
        let h = max(0, bounds.height - 4)
        return CGRect(x: mappedWidth + 2, y: 2, width: w, height: h)
    }

    private func updateSelectionBorder(in layer: CALayer, animate: Bool = false) {
        guard !showingOtherItems, let selection,
              let selectedTile = tiles.first(where: { !$0.isOther && $0.indices.first == selection }) else {
            layer.isHidden = true
            return
        }
        TreemapMotion.setFrame(selectedTile.rect, on: layer, animate: animate && !layer.isHidden)
        layer.isHidden = false
    }

    private func updateSpotlight(animate: Bool = false, refreshContents: Bool = true) {
        guard !spotlightPaused, let lastHoveredID,
              let tile = tiles.first(where: { $0.id == lastHoveredID }),
              let tileLayer = tileLayers[lastHoveredID] else {
            clearHover(fade: !spotlightPaused || lastHoveredID == nil)
            return
        }
        let rect = tile.rect
        let showsSpotlight = rect.width >= 96 && rect.height >= 72
        let changedTile = showsSpotlight && spotlightTileLayer !== tileLayer
        if !showsSpotlight {
            deactivateSpotlight(fade: true)
        } else if changedTile {
            spotlightTileLayer?.clearSpotlight(fade: true)
            spotlightTileLayer = tileLayer
            tileLayer.showSpotlight(textOpacity: spotlightTextOpacity(for: rect))
            TreemapMotion.lift(hoverBorderLayer, size: rect.size)
            TreemapMotion.lift(hoverControlsContainer, size: rect.size)
        } else {
            tileLayer.updateSpotlightTextOpacity(spotlightTextOpacity(for: rect))
            if let backdrop = spotlightBackdrop, backdrop.tileID == tile.id, backdrop.view.frame != rect {
                let sizeChanged = backdrop.view.frame.size != rect.size
                backdrop.view.updateLayout(frame: rect, contentFrame: previewFrame(for: tile, hovered: true))
                if sizeChanged, let layer = backdrop.view.layer {
                    TreemapMotion.liftAroundCenter(layer, size: rect.size)
                }
            }
        }
        if showsSpotlight, let pointer {
            let center = CGPoint(x: (pointer.x - rect.minX) / rect.width, y: (pointer.y - rect.minY) / rect.height)
            let radius = spotlightRadius(rect)
            light.frame = rect
            light.startPoint = center
            light.endPoint = CGPoint(x: center.x + radius / rect.width, y: center.y + radius / rect.height)
            if light.opacity == 0 {
                light.isHidden = false
                TreemapMotion.fade(light, to: 1, duration: TreemapMotion.spotlightIn)
            }
        }
        TreemapMotion.setFrame(tile.rect, on: hoverBorderLayer, animate: animate && !hoverBorderLayer.isHidden,
                               duration: TreemapMotion.hoverGeometry)
        hoverBorderLayer.borderWidth = !tile.isOther && tile.indices.first == selection ? 0 : 1
        hoverBorderLayer.isHidden = false
        let stageable = trashCandidate(for: tile)
        let isConfirming = pendingTrashID == tile.id && stageable.map { !model.isCollected($0.item) } == true && revealedTileID != tile.id
        if pendingTrashID == tile.id && !isConfirming {
            clearPendingTrash()
        }
        let canPreview = previewIndex(for: tile) != nil && revealedTileID != tile.id
        let hasTrash = stageable != nil && revealedTileID != tile.id
        let showExpand = canPreview && !(isConfirming && rect.width < 156)
        let badges = badgeGeometry(for: rect, canPreview: showExpand, hasTrash: hasTrash)
        let wasHidden = hoverControlsContainer.isHidden
        TreemapMotion.setFrame(rect, on: hoverControlsContainer, animate: animate && !wasHidden,
                               duration: TreemapMotion.hoverGeometry)
        hoverControlsContainer.isHidden = badges.expandSide == 0 && badges.trashSide == 0
        updateExpandControl(in: rect, side: badges.expandSide, hasTrash: badges.trashSide > 0)
        updateTrashControl(for: tile, stageable: stageable, badges: badges, confirming: isConfirming)
        updateHoverTooltip(for: tile)
        guard showsSpotlight else { return }
        if changedTile || refreshContents {
            updateHoverContents(for: tile)
            updateSpotlightLabels()
        } else if hoverListing != nil, let pointer, let preview, preview.tileID == tile.id {
            positionSpotlight(preview.host, over: tile, at: pointer)
        }
    }

    private func trashCandidate(for tile: MapView.Tile) -> (index: Int, item: TrashItem)? {
        guard !tile.isOther, let rawIndex = tile.indices.first,
              let active = activeIndex(rawIndex),
              let result = model.result, result.nodes.indices.contains(active) else { return nil }
        // Use model.candidate if verified, otherwise fall back to constructing directly from result.
        // The trash button UI only needs a valid scan node; verification is for staging/collection only.
        if let candidate = model.candidate(active) {
            return (active, candidate)
        }
        guard let item = TrashItem(scan: result, index: active) else { return nil }
        return (active, item)
    }

    private func previewIndex(for tile: MapView.Tile) -> Int? {
        guard !model.isPracticeMap, !tile.isOther, let index = tile.indices.first, let active = activeIndex(index),
              let node = model.result?.nodes[active], node.identity != nil,
              node.kind == .file || node.kind == .directory else { return nil }
        return active
    }

    private func badgeGeometry(for rect: CGRect, canPreview: Bool, hasTrash: Bool) -> (expandSide: CGFloat, trashSide: CGFloat) {
        let tileSide = min(rect.width, rect.height)
        let base = min(33, max(21, 24 + (tileSide - 100) * 0.042))
        let limit = min(rect.height - 8, canPreview && hasTrash ? (rect.width - 12) / 2 : rect.width - 8)
        guard limit >= 14 else {
            if canPreview && hasTrash { return badgeGeometry(for: rect, canPreview: true, hasTrash: false) }
            return (0, 0)
        }
        let side = min(base, max(14, limit / 1.17))
        let reach = min(126, max(32, tileSide * 0.43))
        func size(near x: CGFloat) -> CGFloat {
            guard let pointer, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return side }
            let distance = hypot(pointer.x - x, pointer.y - rect.minY - 4 - side / 2)
            let closeness = 1 - min(1, max(0, distance - side / 2) / reach)
            return min(limit, side * (1 + 0.32 * closeness * closeness * (3 - 2 * closeness)))
        }
        return (canPreview ? size(near: rect.maxX - 4 - side / 2) : 0,
                hasTrash ? size(near: rect.minX + 4 + side / 2) : 0)
    }

    private func updateExpandControl(in rect: CGRect, side: CGFloat, hasTrash: Bool) {
        expandArrow.isHidden = side == 0
        guard side > 0 else { expandHitRect = .zero; return }
        let frame = CGRect(x: rect.width - side - 4, y: 4, width: side, height: side)
        expandArrow.frame = frame
        expandArrow.cornerRadius = min(9, side * 0.24)
        expandIcon.frame = expandArrow.bounds.insetBy(dx: side * 0.21, dy: side * 0.21)
        var hit = frame.offsetBy(dx: rect.minX, dy: rect.minY).insetBy(dx: -4, dy: -4).intersection(rect)
        if hasTrash {
            hit = hit.intersection(CGRect(x: rect.midX, y: rect.minY, width: rect.width / 2, height: rect.height))
        }
        expandHitRect = hit
        let hovered = pointer.map(hit.contains) ?? false
        expandArrow.backgroundColor = (hovered ? AtlasColor.railNS : AtlasColor.canvasNS.withAlphaComponent(0.94)).cgColor
        expandArrow.borderColor = AtlasColor.goldNS.withAlphaComponent(hovered ? 0.9 : 0.26).cgColor
    }

    private func updateTrashControl(
        for tile: MapView.Tile,
        stageable: (index: Int, item: TrashItem)?,
        badges: (expandSide: CGFloat, trashSide: CGFloat),
        confirming: Bool
    ) {
        guard let (_, candidate) = stageable, badges.trashSide > 0 else {
            trashButtonState = .hidden
            trashTileHitRect = .zero
            trashCancelHitRect = .zero
            trashButtonLayer.isHidden = true
            return
        }

        let rect = tile.rect
        let trashSide = badges.trashSide
        let wasHidden = trashButtonLayer.isHidden || trashButtonState == .hidden
        trashButtonLayer.isHidden = false

        let collected = model.isCollected(candidate)
        let maxLeftWidth = badges.expandSide > 0 ? rect.width - badges.expandSide - 14 : rect.width - 8

        let nextState: TrashButtonState
        let pillWidth: CGFloat
        let pillHeight: CGFloat
        let confirmWidth: CGFloat
        let cancelWidth: CGFloat

        if confirming && !collected {
            let showCancel = maxLeftWidth >= 106
            cancelWidth = showCancel ? 24 : 0
            let hasLabel = maxLeftWidth >= 78 && removeTextSize.width > 0
            let naturalConfirm = hasLabel ? (11 + 13 + 5 + removeTextSize.width + 9) : min(56, maxLeftWidth)
            confirmWidth = min(naturalConfirm, maxLeftWidth - cancelWidth)
            pillWidth = confirmWidth + cancelWidth
            pillHeight = min(rect.height - 8, 30)

            let confirmStage = CGRect(x: rect.minX + 4, y: rect.minY + 4, width: confirmWidth, height: pillHeight)
            let confirmHit = CGRect(
                x: max(rect.minX, confirmStage.minX - 4),
                y: max(rect.minY, confirmStage.minY - 4),
                width: confirmStage.width + 4,
                height: min(rect.maxY, confirmStage.maxY + 4) - max(rect.minY, confirmStage.minY - 4)
            )
            trashTileHitRect = confirmHit
            if showCancel {
                let cancelStage = CGRect(x: confirmStage.maxX, y: rect.minY + 4, width: cancelWidth, height: pillHeight)
                trashCancelHitRect = CGRect(
                    x: cancelStage.minX,
                    y: max(rect.minY, cancelStage.minY - 4),
                    width: min(rect.maxX, cancelStage.maxX + 4) - cancelStage.minX,
                    height: min(rect.maxY, cancelStage.maxY + 4) - max(rect.minY, cancelStage.minY - 4)
                )
            } else {
                trashCancelHitRect = .zero
            }
            let overConfirm = pointer.map { trashTileHitRect.contains($0) } ?? false
            let overCancel = showCancel && (pointer.map { trashCancelHitRect.contains($0) } ?? false)
            nextState = .confirming(hoveredConfirm: overConfirm, hoveredCancel: overCancel, showCancel: showCancel, expandedWidth: pillWidth)
        } else {
            pillWidth = trashSide
            pillHeight = trashSide
            confirmWidth = trashSide
            cancelWidth = 0
            let stageBadgeFrame = CGRect(x: rect.minX + 4, y: rect.minY + 4, width: trashSide, height: trashSide)
            var hitRect = stageBadgeFrame.insetBy(dx: -4, dy: -4).intersection(rect)
            if badges.expandSide > 0 {
                hitRect = hitRect.intersection(CGRect(x: rect.minX, y: rect.minY, width: rect.width / 2, height: rect.height))
            }
            trashTileHitRect = hitRect
            trashCancelHitRect = .zero
            let isHovered = !collected && (pointer.map { hitRect.contains($0) } ?? false)
            nextState = collected ? .collected : .ready(hovered: isHovered)
        }

        let targetBounds = CGRect(x: 0, y: 0, width: pillWidth, height: pillHeight)
        let targetPos = CGPoint(x: 4, y: 4 + pillHeight * 0.5)
        let previousState = trashButtonState
        let transitioningExpansion: Bool = {
            switch (previousState, nextState) {
            case (.confirming, .ready), (.ready, .confirming): return true
            default: return false
            }
        }()

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if transitioningExpansion && !reduceMotion {
            let oldBounds = trashButtonLayer.presentation()?.bounds ?? trashButtonLayer.bounds
            let oldPos = trashButtonLayer.presentation()?.position ?? trashButtonLayer.position
            trashButtonLayer.bounds = targetBounds
            trashButtonLayer.position = targetPos
            TreemapMotion.animate(trashButtonLayer, "bounds", from: NSValue(rect: oldBounds), to: NSValue(rect: targetBounds), duration: 0.60)
            TreemapMotion.animate(trashButtonLayer, "position", from: NSValue(point: oldPos), to: NSValue(point: targetPos), duration: 0.60)
        } else {
            trashButtonLayer.bounds = targetBounds
            trashButtonLayer.position = targetPos
        }

        if wasHidden && !reduceMotion {
            let pop = CAKeyframeAnimation(keyPath: "transform.scale")
            pop.values = [0.84, 1.08, 1]
            pop.duration = 0.72
            pop.timingFunction = CAMediaTimingFunction(name: .easeOut)
            trashButtonLayer.add(pop, forKey: "trashAppear")
        }

        if !confirming {
            let iconSide = trashSide * 0.63
            trashButtonLayer.cornerRadius = min(9, trashSide * 0.24)
            trashIconSublayer.bounds = CGRect(x: 0, y: 0, width: iconSide, height: iconSide)
            trashIconSublayer.position = CGPoint(x: pillWidth * 0.5, y: pillHeight * 0.5)
        } else if cancelWidth > 0 {
            let center = CGPoint(x: rect.minX + 4 + confirmWidth + cancelWidth / 2,
                                 y: rect.minY + 4 + pillHeight / 2)
            let distance = pointer.map { hypot($0.x - center.x, $0.y - center.y) } ?? 36
            let proximity = reduceMotion ? 0 : max(0, 1 - distance / 36)
            let iconSide = min(pillHeight - 4, 12 + 4 * proximity)
            trashCancelIconLayer.bounds = CGRect(x: 0, y: 0, width: iconSide, height: iconSide)
        }
        guard nextState != previousState else { return }
        trashButtonState = nextState

        switch nextState {
        case .hidden:
            trashButtonLayer.isHidden = true
        case .collected:
            trashButtonLayer.backgroundColor = AtlasColor.canvasNS.withAlphaComponent(0.82).cgColor
            trashButtonLayer.borderColor = AtlasColor.goldNS.withAlphaComponent(0.32).cgColor
            trashConfirmFillLayer.backgroundColor = nil
            trashIconSublayer.contents = trashIconCollected
            trashIconSublayer.transform = CATransform3DIdentity
            trashConfirmTextLayer.opacity = 0
            trashCancelDividerLayer.opacity = 0
            trashCancelButtonLayer.opacity = 0
        case .ready(let hovered):
            trashButtonLayer.backgroundColor = hovered
                ? AtlasColor.nsColor(rgb: 0x4D1F1F, alpha: 0.96).cgColor
                : AtlasColor.canvasNS.withAlphaComponent(0.88).cgColor
            trashButtonLayer.borderColor = hovered
                ? AtlasColor.nsColor(rgb: 0xFF8A7D, alpha: 0.80).cgColor
                : AtlasColor.nsColor(rgb: 0xFF8070, alpha: 0.28).cgColor
            trashConfirmFillLayer.frame = targetBounds
            trashConfirmFillLayer.backgroundColor = nil
            trashIconSublayer.contents = hovered ? trashIconHover : trashIconNormal
            trashIconSublayer.transform = CATransform3DIdentity
            if transitioningExpansion && !reduceMotion {
                TreemapMotion.fade(trashConfirmTextLayer, to: 0, duration: 0.30)
                TreemapMotion.fade(trashCancelDividerLayer, to: 0, duration: 0.30)
                TreemapMotion.fade(trashCancelButtonLayer, to: 0, duration: 0.30)
            } else {
                trashConfirmTextLayer.opacity = 0
                trashCancelDividerLayer.opacity = 0
                trashCancelButtonLayer.opacity = 0
            }
        case .confirming(let hoveredConfirm, let hoveredCancel, let showCancel, _):
            trashButtonLayer.cornerRadius = 6
            trashButtonLayer.backgroundColor = AtlasColor.nsColor(rgb: 0x3A1718, alpha: 0.96).cgColor
            trashButtonLayer.borderColor = AtlasColor.nsColor(rgb: 0xFF8A7D, alpha: hoveredConfirm ? 0.95 : 0.72).cgColor
            trashConfirmFillLayer.frame = CGRect(x: 0, y: 0, width: confirmWidth, height: pillHeight)
            trashConfirmFillLayer.backgroundColor = hoveredConfirm
                ? AtlasColor.nsColor(rgb: 0xFF8070, alpha: 0.22).cgColor
                : nil

            let hasLabel = maxLeftWidth >= 78 && removeTextSize.width > 0
            trashIconSublayer.bounds = CGRect(x: 0, y: 0, width: 13, height: 13)
            trashIconSublayer.position = CGPoint(x: hasLabel ? 15.5 : confirmWidth * 0.5, y: pillHeight * 0.5)
            trashIconSublayer.contents = trashIconHover
            trashIconSublayer.transform = hoveredConfirm ? CATransform3DMakeScale(1.08, 1.08, 1) : CATransform3DIdentity

            if hasLabel {
                let textX: CGFloat = 26
                trashConfirmTextLayer.frame = CGRect(
                    x: textX,
                    y: (pillHeight - removeTextSize.height) * 0.5,
                    width: removeTextSize.width,
                    height: removeTextSize.height
                )
                if transitioningExpansion && !reduceMotion {
                    TreemapMotion.fade(trashConfirmTextLayer, to: 1, duration: 0.48)
                } else {
                    trashConfirmTextLayer.opacity = 1
                }
            } else {
                trashConfirmTextLayer.opacity = 0
            }

            if showCancel {
                trashCancelDividerLayer.frame = CGRect(x: confirmWidth, y: 5, width: 1, height: max(2, pillHeight - 10))
                trashCancelButtonLayer.frame = CGRect(x: confirmWidth + 1, y: 0, width: max(0, cancelWidth - 1), height: pillHeight)
                trashCancelButtonLayer.backgroundColor = hoveredCancel
                    ? NSColor.white.withAlphaComponent(0.16).cgColor
                    : nil
                trashCancelIconLayer.position = CGPoint(x: max(0, cancelWidth - 1) * 0.5, y: pillHeight * 0.5)
                if transitioningExpansion && !reduceMotion {
                    TreemapMotion.fade(trashCancelDividerLayer, to: 1, duration: 0.42)
                    TreemapMotion.fade(trashCancelButtonLayer, to: 1, duration: 0.42)
                } else {
                    trashCancelDividerLayer.opacity = 1
                    trashCancelButtonLayer.opacity = 1
                }
            } else {
                trashCancelDividerLayer.opacity = 0
                trashCancelButtonLayer.opacity = 0
            }
        }
    }

    private func clearPendingTrash() {
        pendingTrashID = nil
        if model.pendingRemoval != nil {
            model.pendingRemoval = nil
        }
    }

    private func updateHoverTooltip(for tile: MapView.Tile?) {
        guard let tile else {
            toolTip = nil
            return
        }
        if pointer.map(expandHitRect.contains) == true {
            toolTip = "Preview \(tile.name)"
            return
        }
        switch trashButtonState {
        case .ready(true):
            toolTip = "Add \(tile.name) to Collection"
        case .confirming(_, let hoveredCancel, _, _):
            toolTip = hoveredCancel ? "Cancel" : "Confirm removing \(tile.name) to Collection"
        case .collected where pointer.map({ trashTileHitRect.contains($0) }) == true:
            toolTip = "\(tile.name) is already in Collection"
        default:
            toolTip = tile.hasRoomForLabel ? nil : "\(tile.name) · \(tile.sizeLabel)"
        }
    }

    private func spotlightRadius(_ rect: CGRect) -> CGFloat {
        min(116, min(rect.width, rect.height) * 0.39)
    }

    private func positionSpotlight(_ host: TilePreviewHost, over tile: MapView.Tile, at point: CGPoint) {
        let foreground = tileLayers[tile.id]?.spotlightIconFrame?.offsetBy(
            dx: tile.rect.midX - host.frame.minX, dy: tile.rect.midY - host.frame.minY
        )
        let aperture = host.rootView.aperture
        if aperture.foregroundIcon != foreground { aperture.foregroundIcon = foreground }
        host.positionSpotlight(over: tile.rect, at: point, radius: spotlightRadius(tile.rect))
    }

    private func spotlightTextOpacity(for rect: CGRect) -> Float {
        guard let pointer else { return 0.28 }
        let dist = hypot(pointer.x - rect.midX, pointer.y - rect.midY)
        return dist <= spotlightRadius(rect) + 28 ? 0.14 : 0.28
    }

    private func updateSpotlightLabels() {
        guard let layer = spotlightLabels.layer else { return }
        var visible: Set<TreemapTileLayer> = []
        if let spotlightTileLayer { visible.insert(spotlightTileLayer) }
        // A fading aperture can still cover the title after the pointer has left its tile.
        for card in [preview, fadingPreview].compactMap({ $0 }) where card.host.isSpotlight {
            if let tileLayer = tileLayers[card.tileID] { visible.insert(tileLayer) }
        }
        guard visible != elevatedLabels else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for tile in elevatedLabels.subtracting(visible) { tile.moveLabel(to: nil) }
        for tile in visible.subtracting(elevatedLabels) { tile.moveLabel(to: layer) }
        elevatedLabels = visible
        CATransaction.commit()
    }

    private func updateHoverContents(for tile: MapView.Tile) {
        let request = revealedTileID == tile.id ? nil : peekRequest(for: tile, automatic: true)
        if !tile.isOther, request == hoverRequest, request != nil || hoverListing == nil {
            if let hoverListing { showHoverCard(hoverListing, for: tile) }
            return
        }
        hoverTask?.cancel()
        hoverTask = nil
        hoverRequest = request
        // Crossfade directly to a ready listing instead of restoring the pinned card in between.
        if tile.isOther {
            showHoverCard(FolderPeekListing(scan: result, orderedIndices: tile.indices), for: tile)
            return
        }
        if let cached = request?.cached() {
            showHoverCard(cached, for: tile)
            return
        }
        clearHoverPreview(fade: true)
        guard let request else { return }
        hoverTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
            guard let listing = await request.load(), !Task.isCancelled, let self,
                  self.hoverRequest == request, self.lastHoveredID == tile.id,
                  let liveTile = self.tiles.first(where: { $0.id == tile.id }) else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.showHoverCard(listing, for: liveTile)
            CATransaction.commit()
        }
    }

    private func showHoverCard(_ listing: FolderPeekListing, for tile: MapView.Tile) {
        guard !spotlightPaused, let pointer else { return }
        hoverListing = listing
        showPreview(listing, request: hoverRequest, for: tile, spotlight: pointer)
    }

    private func clearHoverPreview(fade: Bool) {
        guard hoverListing != nil else { return }
        hoverListing = nil
        restoreSelectionPreview(fade: fade)
    }

    private func restoreSelectionPreview(fade: Bool = true) {
        guard hoverListing == nil else { return }
        guard let request = currentPeekRequest, let listing = currentPeekListing,
              let tile = tiles.first(where: { $0.id == revealedTileID }),
              request == peekRequest(for: tile) else {
            dismissPreview(fade: fade)
            return
        }
        showPreview(listing, request: request, for: tile, fade: fade)
    }

    private func dismissPreview(fade: Bool) {
        retireSpotlightBackdrop(fade: fade)
        guard let outgoing = preview else { return }
        defer { updateSpotlightLabels() }
        preview = nil
        fadingPreview?.host.removeFromSuperview()
        fadingPreview = nil
        guard fade, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer = outgoing.host.layer else {
            outgoing.host.removeFromSuperview()
            return
        }
        fadingPreview = outgoing
        // Let the next spotlight's label sit above the card that's fading away.
        setCardDepth(TreemapOverlayDepth.retiringCard, on: layer)
        TreemapMotion.fade(layer, to: 0, duration: TreemapMotion.spotlightOut) { [weak self, weak outgoing] in
            MainActor.assumeIsolated {
                guard let self, let outgoing, self.fadingPreview === outgoing else { return }
                outgoing.host.removeFromSuperview()
                self.fadingPreview = nil
                self.updateSpotlightLabels()
            }
        }
    }

    private func updateOtherButton() {
        if !showingOtherItems, let other = tiles.last, other.isOther, !other.hasRoomForLabel {
            otherButtonTile = other
            otherButton.title = other.name
            let fit = otherButton.sizeThatFits(NSSize(width: 240, height: 28))
            let width = ceil(fit.width) + 20
            let height: CGFloat = 24
            otherButton.frame = NSRect(x: 6, y: max(6, bounds.height - 6 - height), width: width, height: height)
            otherButton.toolTip = "\(other.name) · \(other.sizeLabel)"
            otherButton.isHidden = false
        } else {
            otherButtonTile = nil
            otherButton.isHidden = true
        }
    }

    @objc private func otherButtonPressed() {
        guard let other = otherButtonTile else { return }
        openOtherItems(other)
    }

    private func openOtherItems(_ tile: MapView.Tile) {
        guard !model.showingOtherItems, scope == model.currentURL else { return }
        forgetPointer()
        clearHover()
        clearReveal()
        model.selection = nil
        model.otherItemNames = Set(tile.indices.map { result.nodes[$0].name })
        model.feedback(.enter)
    }

    private var emptyTitle: String {
        if model.tour.isScanPaused { return "No tiles to preview" }
        if model.scanningCurrentFolder { return "Finding items…" }
        return excludedNames.isEmpty ? "No sizes to map" : "All mapped items are in Collection"
    }
    private var emptySubtitle: String? {
        if model.scanningCurrentFolder { return nil }
        return excludedNames.isEmpty ? "Use the item list to inspect empty or unavailable entries."
            : "Remove an item from Collection to put it back on the map."
    }

    private func makeEmptyLayer() -> StageEmptyLayer {
        StageEmptyLayer(
            symbolName: "square.grid.2x2",
            title: emptyTitle,
            subtitle: emptySubtitle,
            textColor: AtlasColor.secondaryNS,
            scale: backingScale
        )
    }

    override func layout() {
        if spotlightLabels.frame != bounds { spotlightLabels.frame = bounds }
        if hoverControlsOverlay.frame != bounds { hoverControlsOverlay.frame = bounds }
        if flightOverlay.frame != bounds { flightOverlay.frame = bounds }
        super.layout()
        if otherButtonTile != nil, !otherButton.isHidden {
            let h = otherButton.frame.height
            otherButton.frame.origin = NSPoint(x: 6, y: max(6, bounds.height - 6 - h))
        }
    }

    // MARK: - Pointer & Menu Interaction

    private func visibleRect(for tile: MapView.Tile) -> CGRect {
        tileLayers[tile.id]?.presentation()?.frame ?? tile.rect
    }

    private func pointerIntersectsTile(at point: CGPoint) -> Bool {
        tiles.contains { tile in
            if tile.rect.contains(point) { return true }
            guard let layer = tileLayers[tile.id] else { return false }
            let presented = layer.animationKeys()?.isEmpty == false ? layer.presentation() : nil
            return (presented?.frame ?? layer.frame).contains(point)
        }
    }

    private func tile(at point: CGPoint) -> MapView.Tile? {
        if let preview, !preview.host.isSpotlight, preview.host.frame.contains(point) {
            return tiles.first { $0.id == preview.tileID }
        }
        return tiles.last { visibleRect(for: $0).contains(point) }
            ?? tiles.last { $0.rect.contains(point) }
    }

    override func mouseEntered(with event: NSEvent) {
        mouseMoved(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        trackPointer(convert(event.locationInWindow, from: nil))
    }

    /// For tests only: apply a hover point immediately, bypassing spotlightPaused.
    override func trackPointerImmediate(_ point: CGPoint) {
        pointer = point
        motionEnd = 0
        setHoveredTile(tile(at: point))
        motionEnd = 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateSpotlight(refreshContents: false)
        CATransaction.commit()
    }

    private func trackPointer(_ point: CGPoint) {
        guard !model.tour.guidingMap, !model.showCollection, !showingOtherItems else { return }
        if let revealedTileID, tile(at: point)?.id == revealedTileID {
            forgetPointer()
            if lastHoveredID != nil { clearHover(fade: true) }
            return
        }
        pointer = point
        guard !spotlightPaused else {
            scheduleHover()
            return
        }
        setHoveredTile(tile(at: point))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateSpotlight(refreshContents: false)
        CATransaction.commit()
    }

    private func setHoveredTile(_ tile: MapView.Tile?) {
        guard tile?.id != lastHoveredID else { return }
        trashButtonLayer.removeAnimation(forKey: "trashAppear")
        if tile?.id != pendingTrashID {
            clearPendingTrash()
        }
        lastHoveredID = tile?.id
        updateHoverTooltip(for: tile)
    }

    override func mouseExited(with event: NSEvent) {
        forgetPointer()
        clearHover(fade: true)
    }

    override func cancelOperation(_ sender: Any?) {
        guard pendingTrashID != nil else {
            if revealedTileID != nil { clearReveal() }
            return
        }
        clearPendingTrash()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateSpotlight(refreshContents: false)
        CATransaction.commit()
    }

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.characters == " ", event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
           let tile = tiles.first(where: {
               $0.id == lastHoveredID || (lastHoveredID == nil && !$0.isOther && $0.indices.first == selection)
           }), openTilePreview(tile) {
            return
        }
        super.keyDown(with: event)
    }

    @discardableResult
    private func openTilePreview(_ tile: MapView.Tile) -> Bool {
        guard !model.showCollection, !showingOtherItems, let active = previewIndex(for: tile) else { return false }
        forgetPointer()
        clearHover(fade: true)
        model.showPreview(for: active)
        return true
    }

    override func mouseDown(with event: NSEvent) {
        guard !model.tour.guidingMap, !model.showCollection, !showingOtherItems else { return }
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        if expandHitRect.contains(point), let hoveredTile = tiles.first(where: { $0.id == lastHoveredID }),
           openTilePreview(hoveredTile) {
            return
        }
        if let hoveredID = lastHoveredID,
           let hoveredTile = tiles.first(where: { $0.id == hoveredID }),
           revealedTileID != hoveredTile.id,
           trashButtonState != .hidden,
           let (active, candidate) = trashCandidate(for: hoveredTile) {
            if pendingTrashID == hoveredTile.id {
                if trashCancelHitRect.contains(point) {
                    pointer = point
                    clearPendingTrash()
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    updateSpotlight(refreshContents: false)
                    CATransaction.commit()
                    return
                }
                if trashTileHitRect.contains(point), !model.isCollected(candidate) {
                    forgetPointer()
                    clearPendingTrash()
                    let sourceRect = visibleRect(for: hoveredTile)
                    let iconCG = FileGlyph.cachedGlyphCGImage(for: hoveredTile.icon, side: 32)
                        ?? FileGlyph.fallbackCGImage(for: hoveredTile.icon)
                    tileLayers[hoveredTile.id]?.pulseCollectionDip()
                    clearHover(fade: true)
                    model.stage(active) { item in
                        self.launchCollectionFlight(item: item, from: sourceRect, gradient: hoveredTile.gradient, icon: iconCG)
                    }
                    return
                }
                // Clicking outside the confirmation pill dismisses confirmation cleanly.
                pointer = point
                clearPendingTrash()
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                updateSpotlight(refreshContents: false)
                CATransaction.commit()
                return
            }

            if trashTileHitRect.contains(point) {
                if !model.isCollected(candidate) {
                    pointer = point
                    pendingTrashID = hoveredTile.id
                    model.pendingRemoval = model.removalSummary(for: active)
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    updateSpotlight(refreshContents: false)
                    CATransaction.commit()
                }
                return
            }
        }
        forgetPointer()
        clearPendingTrash()
        guard let tile = tile(at: point) else { clearReveal(); return }
        if tile.isOther {
            if event.clickCount == 1 { openOtherItems(tile) }
            return
        }
        if event.clickCount == 1, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            tileLayers[tile.id]?.pulse()
        }
        activateTile(tile, at: point)
    }

    private func activateTile(_ tile: MapView.Tile, at point: CGPoint) {
        guard !model.isPracticeMap else { return }
        let index = tile.indices[0]
        guard let active = activeIndex(index) else { return }
        if revealedTileID == tile.id && model.selection == active {
            // Ignore the temporary press scale when anchoring a settled tile.
            let rect = spotlightPaused ? visibleRect(for: tile) : tile.rect
            let anchor = anchorUnitPoint(for: rect, in: bounds)
            clearHover()
            clearReveal()
            model.open(active, anchor: anchor, sourceRect: normalizedRect(for: rect, in: bounds))
        } else {
            revealPoint = point
            revealedTileID = tile.id
            if model.selection != active, model.result?.nodes[active].kind == .directory {
                model.feedback(.pin)
            }
            model.select(active)
            updatePeek(for: tile)
            clearHover(fade: true)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard !model.tour.guidingMap, !model.isPracticeMap else { return nil }
        let point = convert(event.locationInWindow, from: nil)
        guard let tile = tile(at: point),
              !tile.isOther,
              let active = activeIndex(tile.indices[0]) else { return nil }
        let menu = NSMenu()
        menuHandler.populate(menu, model: model, index: active)
        return menu.items.isEmpty ? nil : menu
    }

    private func deactivateSpotlight(fade: Bool) {
        hoverTask?.cancel()
        hoverTask = nil
        hoverRequest = nil
        clearHoverPreview(fade: fade)
        spotlightTileLayer?.clearSpotlight(fade: fade)
        spotlightTileLayer = nil
        retireSpotlightBackdrop(fade: fade)
        if fade, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            if light.opacity != 0 {
                TreemapMotion.fade(light, to: 0, duration: TreemapMotion.spotlightOut)
            }
        } else {
            light.removeAnimation(forKey: "treemap.opacity")
            light.opacity = 0
            light.isHidden = true
            fadingPreview?.host.removeFromSuperview()
            fadingPreview = nil
        }
        updateSpotlightLabels()
    }

    private func clearHover(fade: Bool = false) {
        clearPendingTrash()
        lastHoveredID = nil
        toolTip = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        deactivateSpotlight(fade: fade)
        trashButtonLayer.removeAnimation(forKey: "trashAppear")
        hoverControlsContainer.removeAnimation(forKey: "hoverLift")
        hoverControlsContainer.isHidden = true
        expandHitRect = .zero
        trashButtonState = .hidden
        trashTileHitRect = .zero
        trashCancelHitRect = .zero
        hoverBorderLayer.removeAnimation(forKey: "hoverLift")
        hoverBorderLayer.isHidden = true
        CATransaction.commit()
    }

    private func launchCollectionFlight(item: URL, from sourceRect: CGRect, gradient: AtlasRankGradient, icon: CGImage?) {
        let feedback: (AtlasCue) -> Void = { [weak model] cue in
            guard let model, model.collection.contains(where: { $0.id == item }) else { return }
            model.feedback(cue)
        }
        if let coordinator = collectionFlight, let overlay = coordinator.overlayView {
            let converted = overlay.convert(sourceRect, from: self)
            coordinator.launch(item: item, from: converted, gradient: gradient, icon: icon, feedback: feedback)
            return
        }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let hostLayer = flightOverlay.layer else {
            feedback(.collect)
            return
        }
        feedback(.gather)
        let target = CGPoint(x: 24, y: max(24, bounds.height - 24))
        let carrier = CollectionFlightAnimator.launch(
            in: hostLayer,
            scale: backingScale,
            from: sourceRect,
            to: target,
            gradient: gradient,
            icon: icon
        ) { [weak self] carrier in
            self?.activeStageFlights.removeAll { $0 === carrier }
            feedback(.land)
        }
        activeStageFlights.append(carrier)
    }

    private func clearReveal() {
        revealedTileID = nil
        revealPoint = nil
        peekTask?.cancel()
        peekTask = nil
        currentPeekRequest = nil
        currentPeekListing = nil
        restoreSelectionPreview(fade: false)
    }

    private func refreshRevealAfterUpdate() {
        guard revealedTileID != nil else { return }
        // Publishing to SwiftUI must happen after the representable finishes updating.
        Task { @MainActor [weak self] in
            guard let self, let revealedTileID else { return }
            guard let tile = tiles.first(where: { $0.id == revealedTileID }),
                  let active = activeIndex(tile.indices[0]), model.selection == active else {
                clearReveal()
                return
            }
            updatePeek(for: tile)
        }
    }

    private func updatePeek(for tile: MapView.Tile) {
        let request = peekRequest(for: tile)
        if currentPeekRequest == request {
            restoreSelectionPreview()
            return
        }

        peekTask?.cancel()
        peekTask = nil
        currentPeekRequest = request
        currentPeekListing = request?.cached()
        restoreSelectionPreview()
        guard let request, currentPeekListing == nil else { return }

        let tileID = tile.id
        peekTask = Task { @MainActor [weak self] in
            guard let listing = await request.load(), !Task.isCancelled, let self,
                  self.revealedTileID == tileID, self.currentPeekRequest == request else { return }
            self.currentPeekListing = listing
            self.restoreSelectionPreview()
        }
    }

    // Keep the live grid (and its loaded icons) in place as the aperture moves.
    private func showPreview(_ listing: FolderPeekListing, request: FolderPeekRequest?, for tile: MapView.Tile,
                             spotlight point: CGPoint? = nil, fade: Bool = true) {
        var sizes = [Int: String]()
        if !tile.isOther {
            let candidates = Set([2, 3, 4, 6].flatMap { listing.previewIndices(limit: $0) })
            for index in candidates {
                sizes[index] = model.previewSize(for: listing.scan.nodes[index], at: listing.scan.url(for: index))
            }
        }
        let showOpenHint = !model.tour.targetsFolder
        func makePreview(aperture: TilePreviewAperture = TilePreviewAperture()) -> TilePreview {
            TilePreview(title: tile.name, listing: listing, sizeLabel: tile.sizeLabel,
                        sizes: sizes, metric: model.metric, aperture: aperture, showOpenHint: showOpenHint)
        }
        let rect = previewFrame(for: tile, hovered: point != nil)
        let duration = fade && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? TreemapMotion.spotlightIn : 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let host: TilePreviewHost
        if let preview, preview.matches(tile.id, request: request),
           point != nil || !preview.host.isSpotlight || preview.host.frame == rect {
            host = preview.host
        } else {
            // If the pointer comes right back, reverse the fade on the same grid.
            let returning = fadingPreview.flatMap { $0.matches(tile.id, request: request) && $0.host.frame == rect ? $0 : nil }
            if returning != nil { fadingPreview = nil }
            dismissPreview(fade: fade)
            if let returning {
                host = returning.host
            } else {
                host = TilePreviewHost(rootView: makePreview())
                host.sizingOptions = []
                host.wantsLayer = true
                addSubview(host)
                host.layer?.opacity = 0
            }
            preview = Preview(host: host, tileID: tile.id, request: request)
        }
        if host.rootView.sizeLabel != tile.sizeLabel || host.rootView.metric != model.metric
            || host.rootView.showOpenHint != showOpenHint
            || (tile.isOther && host.rootView.listing.orderedIndices != listing.orderedIndices) {
            host.rootView = makePreview(aperture: host.rootView.aperture)
        }
        host.frame = rect
        if let point {
            positionSpotlight(host, over: tile, at: point)
            showSpotlightBackdrop(listing, request: request, for: tile, contentFrame: rect, sizes: sizes,
                                  aperture: host.rootView.aperture, duration: duration)
        } else {
            retireSpotlightBackdrop(fade: fade)
            let origin = revealPoint ?? CGPoint(x: tile.rect.midX, y: tile.rect.midY)
            let anchor = CGPoint(x: min(rect.maxX, max(rect.minX, origin.x)),
                                 y: min(rect.maxY, max(rect.minY, origin.y)))
            host.revealFullCard(from: anchor, duration: duration > 0 ? 0.56 : 0)
        }
        if let layer = host.layer {
            setCardDepth(host.isSpotlight ? TreemapOverlayDepth.aperture : TreemapOverlayDepth.pinnedCard, on: layer)
            if layer.opacity == 0 { TreemapMotion.fade(layer, to: 1, duration: duration) }
        }
        updateSpotlightLabels()
        CATransaction.commit()
    }

    private func showSpotlightBackdrop(_ listing: FolderPeekListing, request: FolderPeekRequest?, for tile: MapView.Tile,
                                       contentFrame: CGRect, sizes: [Int: String], aperture: TilePreviewAperture,
                                       duration: CFTimeInterval) {
        if let existing = spotlightBackdrop, existing.matches(tile.id, request: request) {
            let sizeChanged = existing.view.frame.size != tile.rect.size
            if existing.sizeLabel != tile.sizeLabel || existing.metric != model.metric
                || (tile.isOther && existing.orderedIndices != listing.orderedIndices) {
                existing.sizeLabel = tile.sizeLabel
                existing.metric = model.metric
                existing.orderedIndices = listing.orderedIndices
                existing.view.update(frame: tile.rect, contentFrame: contentFrame, listing: listing,
                                     title: tile.name, sizeLabel: tile.sizeLabel, sizes: sizes)
            } else if existing.view.frame != tile.rect || existing.view.hostingView.frame != contentFrame.offsetBy(dx: -tile.rect.minX, dy: -tile.rect.minY) {
                existing.view.updateLayout(frame: tile.rect, contentFrame: contentFrame)
            }
            if sizeChanged, let layer = existing.view.layer {
                TreemapMotion.liftAroundCenter(layer, size: tile.rect.size)
            }
            return
        }
        retireSpotlightBackdrop(fade: duration > 0)
        let view = SpotlightBackdropView(frame: tile.rect, contentFrame: contentFrame, listing: listing,
                                         title: tile.name, sizeLabel: tile.sizeLabel, sizes: sizes, aperture: aperture)
        addSubview(view, positioned: .below, relativeTo: nil)
        if let layer = view.layer {
            setCardDepth(TreemapOverlayDepth.backdrop, on: layer)
            TreemapMotion.fade(layer, to: 0.35, duration: duration)
            TreemapMotion.liftAroundCenter(layer, size: tile.rect.size)
        }
        spotlightBackdrop = SpotlightBackdrop(view: view, tileID: tile.id, request: request,
                                              sizeLabel: tile.sizeLabel, metric: model.metric,
                                              orderedIndices: listing.orderedIndices)
    }

    private func retireSpotlightBackdrop(fade: Bool) {
        if let outgoing = spotlightBackdrop?.view {
            spotlightBackdrop = nil
            if fade, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer = outgoing.layer {
                layer.removeAnimation(forKey: "hoverLift")
                fadingBackdrops.append(outgoing)
                TreemapMotion.fade(layer, to: 0, duration: TreemapMotion.spotlightOut) { [weak self, weak outgoing] in
                    MainActor.assumeIsolated {
                        guard let self, let outgoing else { return }
                        outgoing.removeFromSuperview()
                        self.fadingBackdrops.removeAll { $0 === outgoing }
                    }
                }
            } else {
                outgoing.removeFromSuperview()
            }
        }
        if !fade || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            for stale in fadingBackdrops { stale.removeFromSuperview() }
            fadingBackdrops.removeAll()
        }
    }

    private func setCardDepth(_ depth: CGFloat, on layer: CALayer) {
        guard layer.zPosition != depth else { return }
        layer.zPosition = depth
        // AppKit paints view-backed content in subview order in some render paths.
        sortSubviews({ lhs, rhs, _ in
            let left = lhs.layer?.zPosition ?? 0
            let right = rhs.layer?.zPosition ?? 0
            return left == right ? .orderedSame : left < right ? .orderedAscending : .orderedDescending
        }, context: nil)
    }

    private func previewFrame(for tile: MapView.Tile, hovered: Bool) -> CGRect {
        let rect = tile.rect
        guard rect.width < 192 || rect.height < 115 else { return rect }
        let size = CGSize(width: min(210, bounds.width), height: min(124, bounds.height))
        if hovered {
            return CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2,
                          width: size.width, height: size.height)
        }
        let x = min(max(0, rect.midX - size.width / 2), bounds.width - size.width)
        let y = rect.minY >= size.height + 5 ? rect.minY - size.height - 5 : min(rect.maxY + 5, bounds.height - size.height)
        return CGRect(origin: CGPoint(x: x, y: max(0, y)), size: size)
    }

    // MARK: - Accessibility

    override func isAccessibilityElement() -> Bool { false }

    override func accessibilityChildren() -> [Any]? {
        guard !showingOtherItems else { return [] }
        var elements: [Any]
        if let cachedAccessibility {
            elements = otherButton.isHidden ? cachedAccessibility : cachedAccessibility + [otherButton]
        } else {
            var built: [NSAccessibilityElement] = []
            built.reserveCapacity(tiles.count)
            for tile in tiles {
                if tile.isOther && !tile.hasRoomForLabel { continue }
                let elem = NSAccessibilityElement()
                elem.setAccessibilityParent(self)
                elem.setAccessibilityRole(.button)
                elem.setAccessibilityLabel(tile.name)
                elem.setAccessibilityValue(tile.sizeLabel)
                if tile.isOther {
                    elem.setAccessibilityIdentifier("otherMapItems")
                } else {
                    elem.setAccessibilityIdentifier("tile-\(tile.indices[0])")
                    if previewIndex(for: tile) != nil {
                        let action = NSAccessibilityCustomAction(name: "Preview \(tile.name)") { [weak self] in
                            self?.openTilePreview(tile) ?? false
                        }
                        elem.setAccessibilityCustomActions([action])
                    }
                }
                let screenRect = window.map { $0.convertToScreen(convert(tile.rect, to: nil)) } ?? tile.rect
                elem.setAccessibilityFrame(screenRect)
                built.append(elem)
            }
            cachedAccessibility = built
            elements = otherButton.isHidden ? built : built + [otherButton]
        }
        if let hoveredID = lastHoveredID,
           let hoveredTile = tiles.first(where: { $0.id == hoveredID }),
           revealedTileID != hoveredID,
           trashButtonState != .hidden,
           !trashTileHitRect.isEmpty {
            let trashElem = NSAccessibilityElement()
            trashElem.setAccessibilityParent(self)
            trashElem.setAccessibilityRole(.button)
            let isCollected = trashButtonState == .collected
            trashElem.setAccessibilityLabel(isCollected ? "\(hoveredTile.name) in Collection" : "Add \(hoveredTile.name) to Collection")
            trashElem.setAccessibilityIdentifier("tileTrashButton")
            trashElem.setAccessibilityEnabled(!isCollected)
            let screenRect = window.map { $0.convertToScreen(convert(trashTileHitRect, to: nil)) } ?? trashTileHitRect
            trashElem.setAccessibilityFrame(screenRect)
            elements.append(trashElem)
        }
        return elements
    }

    // MARK: - Treemap Layout

    private func computeLayout(in bounds: CGRect, preferred visibleTiles: [MapView.TileID]) -> (tiles: [MapView.Tile], mappedWidth: CGFloat, waiting: Bool) {
        let available = excludedNames.isEmpty ? indices : indices.filter { !excludedNames.contains(result.nodes[$0].name) }
        let folders = available.filter { result.nodes[$0].kind == .directory }
        let measuredFolders = folders.count { model.metric.value(result.nodes[$0]) > 0 }
        let waiting = (model.scanningCurrentFolder || model.showingListing) && !folders.isEmpty && measuredFolders == 0
        let mappedWidth = mapWidth(bounds.width, folders: folders.count, measuredFolders: measuredFolders, waiting: waiting)
        let mapBounds = CGRect(x: 0, y: 0, width: mappedWidth, height: bounds.height)
        return (computeTiles(in: mapBounds, indices: available, waiting: waiting, folders: folders, preferred: visibleTiles), mappedWidth, waiting)
    }

    private func mapWidth(_ width: CGFloat, folders: Int, measuredFolders: Int, waiting: Bool) -> CGFloat {
        guard model.scanningCurrentFolder, !model.tour.isScanPaused, !model.showingPreviousResult, !waiting else { return width }
        let folderCoverage = folders > 0 ? Double(measuredFolders) / Double(folders) : 1
        let coverage = model.estimatedScanFraction ?? folderCoverage
        return width * (0.43 + 0.57 * coverage)
    }

    private func computeTiles(in bounds: CGRect, indices: [Int], waiting: Bool, folders: [Int], preferred visibleTiles: [MapView.TileID]) -> [MapView.Tile] {
        let metric = model.metric
        let pixelScale = model.scanningCurrentFolder ? backingScale : nil
        let seeds = Int(min(6, max(4, bounds.width / 140)))
        let mapped = waiting ? Array(folders.prefix(seeds)) : indices
        let weights = mapped.map { waiting ? 1 : metric.value(result.nodes[$0]) }
        let ranked = weights.indices.filter { weights[$0] > 0 }.sorted {
            weights[$0] == weights[$1] ? $0 < $1 : weights[$0] > weights[$1]
        }
        let ranks = Dictionary(uniqueKeysWithValues: ranked.enumerated().map { ($0.element, $0.offset) })
        let totalPositiveBytes = ranked.reduce(0.0) { $0 + Double(weights[$1]) }
        let favorites = Set(visibleTiles)
        var positions: [MapView.TileID: Int] = [:]
        for (position, index) in mapped.enumerated() {
            let id = tileID(index)
            if favorites.contains(id) { positions[id] = position }
        }
        let preferred = visibleTiles.compactMap { positions[$0] }

        return Treemap.withBottomStrip(weights: weights, within: bounds, keeping: preferred).map { layout in
            let insetRect = layout.rect.insetBy(dx: min(2, layout.rect.width * 0.25),
                                                dy: min(2, layout.rect.height * 0.25))
            let rect = pixelScale.map { pixelAlignedRect(insetRect, scale: $0) } ?? insetRect
            let members = layout.indices.map { mapped[$0] }
            if layout.isGroup {
                let bytes = layout.indices.reduce(0) { $0 + weights[$1] }
                let name = members.count == 1 ? "1 other item" : "\(members.count) other items"
                let gradient = AtlasRankGradient.forItem(rank: ranked.count, count: ranked.count,
                                                        share: Double(bytes) / max(1, totalPositiveBytes), kind: .unavailable,
                                                        isOther: true, isWaiting: waiting)
                return MapView.Tile(placement: MapView.Placement(id: .other, rect: rect), indices: members,
                                    name: name, size: bytes, icon: .symbol("square.stack"),
                                    gradient: gradient, waiting: waiting)
            }
            let position = layout.indices[0]
            let index = members[0]
            let item = result.nodes[index]
            let appearance = FileAppearance(item, url: result.url(for: index))
            let gradient = AtlasRankGradient.forItem(rank: ranks[position] ?? 0, count: ranked.count,
                                                     share: Double(weights[position]) / max(1, totalPositiveBytes),
                                                     kind: item.kind, isWaiting: waiting)
            return MapView.Tile(placement: MapView.Placement(id: tileID(index), rect: rect), indices: members,
                                name: item.name, size: metric.value(item), icon: appearance.icon,
                                gradient: gradient, waiting: waiting, share: Double(weights[position]) / max(1, totalPositiveBytes))
        }
    }

    private func pixelAlignedRect(_ rect: CGRect, scale: CGFloat) -> CGRect {
        let left = (rect.minX * scale).rounded() / scale
        let right = (rect.maxX * scale).rounded() / scale
        let top = (rect.minY * scale).rounded() / scale
        let bottom = (rect.maxY * scale).rounded() / scale
        let alignedWidth = right > left
        let alignedHeight = bottom > top
        return CGRect(x: alignedWidth ? left : rect.minX, y: alignedHeight ? top : rect.minY,
                      width: alignedWidth ? right - left : rect.width, height: alignedHeight ? bottom - top : rect.height)
    }

    private func tileID(_ index: Int) -> MapView.TileID {
        let item = result.nodes[index]
        return item.identity == nil ? .unavailable(index) : .item(item.name)
    }

    private func peekRequest(for tile: MapView.Tile, automatic: Bool = false) -> FolderPeekRequest? {
        guard scope == model.currentURL, !tile.isOther else { return nil }
        let index = tile.indices[0]
        let item = result.nodes[index]
        guard item.kind == .directory, let identity = item.identity else { return nil }
        let url = result.url(for: index)
        if automatic && MediaLibraryPolicy.contains(url) { return nil }
        guard model.canPeek(at: url) else { return nil }
        return FolderPeekRequest(url: url, identity: identity)
    }

    private func anchorUnitPoint(for rect: CGRect, in bounds: CGRect) -> UnitPoint {
        guard let normalized = normalizedRect(for: rect, in: bounds) else { return .center }
        return UnitPoint(x: normalized.midX, y: normalized.midY)
    }

    private func normalizedRect(for rect: CGRect, in bounds: CGRect) -> CGRect? {
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let clipped = bounds.intersection(rect)
        guard !clipped.isEmpty else { return nil }
        let x = (clipped.minX - bounds.minX) / bounds.width
        let y = (clipped.minY - bounds.minY) / bounds.height
        return CGRect(x: x, y: y, width: min(1 - x, clipped.width / bounds.width),
                      height: min(1 - y, clipped.height / bounds.height))
    }

    private func activeIndex(_ index: Int) -> Int? {
        guard let current = model.result, current.rootURL == result.rootURL,
              result.nodes.indices.contains(index) else { return nil }
        let item = result.nodes[index]
        if current.nodes.indices.contains(index), current.nodes[index].name == item.name { return index }
        return current.nodes[0].children.first { current.nodes[$0].name == item.name }
    }

    private static func makeSelectionBorderLayer() -> CALayer {
        let layer = CALayer()
        layer.cornerRadius = 6
        layer.borderWidth = 2
        layer.borderColor = AtlasColor.goldNS.cgColor
        layer.isHidden = true
        layer.zPosition = 10
        return layer
    }

    private static func makeHoverBorderLayer() -> CALayer {
        let layer = CALayer()
        layer.cornerRadius = 6
        layer.borderColor = AtlasColor.goldNS.cgColor
        layer.shadowColor = AtlasColor.goldNS.cgColor
        layer.shadowOpacity = 0.5
        layer.shadowRadius = 5
        layer.shadowOffset = .zero
        layer.isHidden = true
        layer.zPosition = 11
        return layer
    }
}

// MARK: - CoreAnimation Tile Layers

private enum TreemapOverlayDepth {
    static let backdrop: CGFloat = -1
    static let retiringCard: CGFloat = 11.5
    static let aperture: CGFloat = 12
    static let glow: CGFloat = 13
    static let label: CGFloat = 14
    static let hoverControls: CGFloat = 14.5
    static let pinnedCard: CGFloat = 15
    static let flight: CGFloat = 20
}

// Keep the live folder grid below the translucent tile gradient so the
// tile's colored glass tints the actual folder contents underneath.
private final class SpotlightBackdropView: NSView {
    let hostingView: NSHostingView<AnyView>
    private let aperture: TilePreviewAperture

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init(frame: CGRect, contentFrame: CGRect, listing: FolderPeekListing,
         title: String, sizeLabel: String, sizes: [Int: String], aperture: TilePreviewAperture) {
        let host = NSHostingView(rootView: Self.makeContent(listing: listing, title: title, sizeLabel: sizeLabel,
                                                            sizes: sizes, aperture: aperture))
        host.sizingOptions = []
        host.frame = contentFrame.offsetBy(dx: -frame.minX, dy: -frame.minY)
        self.hostingView = host
        self.aperture = aperture
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerRadius = 6
        layer?.opacity = 0
        addSubview(host)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func updateLayout(frame: CGRect, contentFrame: CGRect) {
        self.frame = frame
        hostingView.frame = contentFrame.offsetBy(dx: -frame.minX, dy: -frame.minY)
    }

    func update(frame: CGRect, contentFrame: CGRect, listing: FolderPeekListing,
                title: String, sizeLabel: String, sizes: [Int: String]) {
        updateLayout(frame: frame, contentFrame: contentFrame)
        hostingView.rootView = Self.makeContent(listing: listing, title: title, sizeLabel: sizeLabel,
                                                sizes: sizes, aperture: aperture)
    }

    private static func makeContent(listing: FolderPeekListing, title: String, sizeLabel: String,
                                    sizes: [Int: String], aperture: TilePreviewAperture) -> AnyView {
        AnyView(
            SpotlightBackdropContent(listing: listing, title: title, sizeLabel: sizeLabel, sizes: sizes, aperture: aperture)
                .environment(\.colorScheme, .dark)
        )
    }
}

private struct SpotlightBackdropContent: View {
    let listing: FolderPeekListing
    let title: String
    let sizeLabel: String
    let sizes: [Int: String]
    let aperture: TilePreviewAperture

    var body: some View {
        FolderPeek(title: title, listing: listing, sizeLabel: sizeLabel, sizes: sizes,
                   showHeader: false, foregroundIcon: aperture.foregroundIcon)
            .foregroundStyle(AtlasColor.ivory)
    }
}

// Paint temporary hover chrome and labels inside dedicated non-hit-testing AppKit overlays
// so they layer cleanly over both the spotlight aperture and AppKit snapshots.
private final class TreemapStageOverlay: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: CGPoint) -> NSView? { nil }

    init(zPosition: CGFloat) {
        super.init(frame: .zero)
        let root = CALayer()
        root.isGeometryFlipped = true
        root.zPosition = zPosition
        layer = root
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
}

private enum TreemapMotion {
    static let open = 0.78
    static let close = 0.61
    static let reflow: CFTimeInterval = 0.30
    static let listMorph: CFTimeInterval = 0.48
    static let hoverGeometry: CFTimeInterval = 0.48
    static let entrance = 1.43
    static let spotlightIn: CFTimeInterval = 0.34
    static let spotlightOut: CFTimeInterval = 0.31
    static func entranceTime(_ rank: Int) -> Double { entrance + Double(min(rank, 7)) * 0.07 }

    @MainActor
    static func fade(_ layer: CALayer, to opacity: Float, duration: CFTimeInterval, completion: (() -> Void)? = nil) {
        let from = layer.presentation()?.opacity ?? layer.opacity
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock(completion)
        layer.opacity = opacity
        if duration > 0, from != opacity, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = from
            fade.toValue = opacity
            fade.duration = duration
            fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(fade, forKey: "treemap.opacity")
        } else {
            layer.removeAnimation(forKey: "treemap.opacity")
        }
        CATransaction.commit()
    }

    private static func liftScale(for size: CGSize) -> CGFloat {
        1 + min(0.045, 5 / max(1, size.width, size.height))
    }

    @MainActor
    static func lift(_ layer: CALayer, size: CGSize) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let lift = CABasicAnimation(keyPath: "transform.scale")
        lift.fromValue = 1
        lift.toValue = liftScale(for: size)
        lift.duration = 0.48
        lift.timingFunction = CAMediaTimingFunction(name: .easeOut)
        lift.fillMode = .forwards
        lift.isRemovedOnCompletion = false
        layer.add(lift, forKey: "hoverLift")
    }

    @MainActor
    static func liftAroundCenter(_ layer: CALayer, size: CGSize) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let scale = liftScale(for: size)
        let cx = size.width * 0.5
        let cy = size.height * 0.5
        var target = CATransform3DMakeTranslation(cx, cy, 0)
        target = CATransform3DScale(target, scale, scale, 1)
        target = CATransform3DTranslate(target, -cx, -cy, 0)
        let lift = CABasicAnimation(keyPath: "transform")
        lift.fromValue = NSValue(caTransform3D: layer.presentation()?.transform ?? CATransform3DIdentity)
        lift.toValue = NSValue(caTransform3D: target)
        lift.duration = 0.48
        lift.timingFunction = CAMediaTimingFunction(name: .easeOut)
        lift.fillMode = .forwards
        lift.isRemovedOnCompletion = false
        layer.add(lift, forKey: "hoverLift")
    }

    static func animate(_ layer: CALayer, _ key: String, from: Any?, to: Any?, duration: CFTimeInterval? = nil) {
        guard let from, let to else { return }
        let animation = CABasicAnimation(keyPath: key)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration ?? reflow
        animation.timingFunction = duration == nil
            ? CAMediaTimingFunction(controlPoints: 0.28, 0.52, 0.54, 1)
            : CAMediaTimingFunction(controlPoints: 0.2, 1, 0.3, 1)
        layer.add(animation, forKey: "treemap.\(key)")
    }

    static func setFrame(_ frame: CGRect, on layer: CALayer, animate: Bool, duration: CFTimeInterval? = nil) {
        let position = CGPoint(x: frame.minX + frame.width * layer.anchorPoint.x,
                               y: frame.minY + frame.height * layer.anchorPoint.y)
        let bounds = CGRect(origin: layer.bounds.origin, size: frame.size)
        if !animate {
            layer.removeAnimation(forKey: "treemap.position")
            layer.removeAnimation(forKey: "treemap.bounds")
        }
        let positionChanged = layer.position != position
        let boundsChanged = layer.bounds != bounds
        guard positionChanged || boundsChanged else { return }
        let presented = animate ? layer.presentation() : nil
        if positionChanged {
            let old = presented?.position ?? layer.position
            layer.position = position
            if animate { Self.animate(layer, "position", from: old, to: position, duration: duration) }
        }
        if boundsChanged {
            let old = presented?.bounds ?? layer.bounds
            layer.bounds = bounds
            if animate { Self.animate(layer, "bounds", from: old, to: bounds, duration: duration) }
        }
    }

    static func setPosition(_ position: CGPoint, on layer: CALayer, animate: Bool) {
        guard layer.position != position else { return }
        let old = animate ? layer.presentation()?.position ?? layer.position : layer.position
        layer.position = position
        if animate { Self.animate(layer, "position", from: old, to: position) }
    }
}

@MainActor
private final class TreemapTileLayer: SilentLayer {
    private let gradient = SilentGradientLayer()
    private let grain = SilentLayer()
    private var glassSheen: SilentGradientLayer?
    private var labelLayer: TreemapTileLabelLayer?
    private weak var labelOverlay: CALayer?
    private var iconTask: Task<Void, Never>?
    private var loadingIconSource: FileGlyph.Source?
    private var loadingIconBucket: CGFloat = 0
    private var iconIsFallback = false
    private var currentGradient: AtlasRankGradient?
    private var currentName = ""
    private var currentSizeLabel = ""
    private var currentIcon: FileGlyph.Source?
    private var currentWaiting = false

    init(tile: MapView.Tile, scale: CGFloat) {
        let sizeLabel = tile.label
        self.currentGradient = tile.gradient
        self.currentName = tile.name
        self.currentSizeLabel = sizeLabel
        self.currentIcon = tile.icon
        self.currentWaiting = tile.waiting
        super.init()

        frame = tile.rect
        masksToBounds = true
        cornerRadius = 6
        borderWidth = 1
        borderColor = tile.gradient.borderCGColor

        gradient.frame = CGRect(origin: .zero, size: tile.rect.size)
        gradient.type = .radial
        gradient.startPoint = CGPoint(x: 0.09, y: -0.12)
        gradient.endPoint = CGPoint(x: 1.18, y: 1.04)
        gradient.locations = [0.0, 0.49, 1.0]
        gradient.allowsGroupOpacity = true
        gradient.colors = tile.gradient.surfaceColors
        addSublayer(gradient)
        grain.contents = AtlasGrain.bitmap
        grain.contentsScale = scale
        grain.contentsGravity = .resize
        grain.opacity = 0.68
        grain.frame = gradient.bounds
        gradient.addSublayer(grain)

        rebuildLabelIfNeeded(
            tile: tile,
            sizeLabel: sizeLabel,
            scale: scale,
            animate: false,
            previousCenter: nil,
            iconChanged: true
        )
    }

    override init(layer: Any) {
        // Presentation copies only expose the Core Animation properties.
        super.init(layer: layer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func cancelIconLoad() {
        iconTask?.cancel()
        iconTask = nil
        loadingIconSource = nil
        loadingIconBucket = 0
    }

    func morphToRow(_ row: CGRect, opening: Bool) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        var target = CATransform3DMakeTranslation(row.midX - position.x, row.midY - position.y, 0)
        target = CATransform3DScale(target, row.width / bounds.width, row.height / bounds.height, 1)
        let key = "treemap.listMorph"
        let start = animation(forKey: key) != nil ? presentation()?.transform : nil
        let motion = CABasicAnimation(keyPath: "transform")
        motion.fromValue = NSValue(caTransform3D: start ?? (opening ? CATransform3DIdentity : target))
        motion.toValue = NSValue(caTransform3D: opening ? target : CATransform3DIdentity)
        motion.duration = TreemapMotion.listMorph
        motion.timingFunction = CAMediaTimingFunction(controlPoints: 0.24, 0.8, 0.24, 1)
        add(motion, forKey: key)

        // Fade lettering before the tile stretches, then restore it as Back settles.
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = opening ? [1, 0, 0] : [0, 0, 1]
        fade.keyTimes = [0, opening ? 0.18 : 0.55, 1]
        fade.duration = motion.duration
        labelLayer?.add(fade, forKey: key)
    }

    func showSpotlight(textOpacity: Float) {
        // Reveal the underlying folder grid faintly through the tinted glass tile while enlarging the icon and dimming text.
        TreemapMotion.fade(gradient, to: 0.46, duration: TreemapMotion.spotlightIn)
        TreemapMotion.fade(glassSheen ?? makeGlassSheen(), to: 1, duration: TreemapMotion.spotlightIn)
        TreemapMotion.lift(self, size: bounds.size)
        labelLayer?.setSpotlight(active: true, textOpacity: textOpacity, duration: TreemapMotion.spotlightIn)
    }

    func updateSpotlightTextOpacity(_ textOpacity: Float) {
        labelLayer?.setSpotlight(active: true, textOpacity: textOpacity, duration: TreemapMotion.spotlightIn)
    }

    var spotlightIconFrame: CGRect? { labelLayer?.centeredIconFrame }

    func clearSpotlight(fade: Bool) {
        let duration = fade ? TreemapMotion.spotlightOut : 0
        TreemapMotion.fade(gradient, to: 1, duration: duration)
        if let glassSheen { TreemapMotion.fade(glassSheen, to: 0, duration: duration) }
        removeAnimation(forKey: "hoverLift")
        labelLayer?.setSpotlight(active: false, textOpacity: 1, duration: duration)
    }

    private func makeGlassSheen() -> SilentGradientLayer {
        let sheen = SilentGradientLayer()
        sheen.frame = gradient.frame
        sheen.startPoint = CGPoint(x: 0.04, y: 0)
        sheen.endPoint = CGPoint(x: 0.55, y: 0.64)
        sheen.colors = [AtlasColor.ivoryNS.withAlphaComponent(0.20).cgColor,
                        AtlasColor.ivoryNS.withAlphaComponent(0.045).cgColor,
                        AtlasColor.ivoryNS.withAlphaComponent(0).cgColor]
        sheen.locations = [0, 0.20, 0.58]
        sheen.opacity = 0
        insertSublayer(sheen, above: gradient)
        glassSheen = sheen
        return sheen
    }

    func moveLabel(to overlay: CALayer?) {
        labelOverlay = overlay
        guard let labelLayer else { return }
        labelLayer.removeAnimation(forKey: "treemap.position")
        attachLabel(labelLayer)
    }

    private func labelCenter() -> CGPoint {
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        guard labelOverlay != nil, let stage = superlayer?.superlayer else { return center }
        // The foreground view shares the stage's coordinates, even if AppKit
        // has not joined their backing layer trees yet.
        return convert(center, to: stage)
    }

    private func attachLabel(_ label: TreemapTileLabelLayer) {
        (labelOverlay ?? self).addSublayer(label)
        label.shadowOpacity = labelOverlay == nil ? 0 : 0.72
        label.position = labelCenter()
    }

    func updateScale(_ scale: CGFloat) {
        labelLayer?.updateDisplayScale(scale)
    }

    func update(tile: MapView.Tile, scale: CGFloat, animateRect: Bool) {
        let sizeChanged = bounds.size != tile.rect.size
        let positionChanged = frame.origin != tile.rect.origin
        let sizeLabel = tile.label
        let iconChanged = currentIcon != tile.icon
        let contentChanged = currentName != tile.name
            || currentSizeLabel != sizeLabel
            || iconChanged
            || currentWaiting != tile.waiting
            || sizeChanged
        let previousCenter: CGPoint? = if animateRect && contentChanged && labelLayer == nil && tile.hasRoomForLabel {
            (sizeChanged ? presentation()?.bounds : nil).map { CGPoint(x: $0.midX, y: $0.midY) }
                ?? CGPoint(x: bounds.midX, y: bounds.midY)
        } else {
            nil
        }

        if !animateRect {
            gradient.removeAnimation(forKey: "treemap.colors")
            removeAnimation(forKey: "treemap.borderColor")
            labelLayer?.removeAnimation(forKey: "treemap.position")
            labelLayer?.removeAnimation(forKey: "treemap.opacity")
            removeAnimation(forKey: "treemap.entrance")
        }
        if currentGradient != tile.gradient {
            currentGradient = tile.gradient
            let oldColors = animateRect ? gradient.presentation()?.colors ?? gradient.colors : nil
            let oldBorder = animateRect ? presentation()?.borderColor ?? borderColor : nil
            let colors = tile.gradient.surfaceColors
            let border = tile.gradient.borderCGColor
            gradient.colors = colors
            borderColor = border
            if animateRect {
                TreemapMotion.animate(gradient, "colors", from: oldColors, to: colors)
                TreemapMotion.animate(self, "borderColor", from: oldBorder, to: border)
            }
        }

        if sizeChanged || positionChanged || !animateRect {
            TreemapMotion.setFrame(tile.rect, on: self, animate: animateRect)
        }
        if sizeChanged || !animateRect {
            let surfaceFrame = CGRect(origin: .zero, size: tile.rect.size)
            TreemapMotion.setFrame(surfaceFrame, on: gradient, animate: animateRect)
            TreemapMotion.setFrame(surfaceFrame, on: grain, animate: animateRect)
            if let glassSheen { TreemapMotion.setFrame(surfaceFrame, on: glassSheen, animate: animateRect) }
        }
        if contentChanged {
            currentName = tile.name
            currentSizeLabel = sizeLabel
            currentIcon = tile.icon
            currentWaiting = tile.waiting
            rebuildLabelIfNeeded(
                tile: tile,
                sizeLabel: sizeLabel,
                scale: scale,
                animate: animateRect,
                previousCenter: previousCenter,
                iconChanged: iconChanged
            )
        } else if positionChanged, labelOverlay != nil, let labelLayer {
            TreemapMotion.setPosition(labelCenter(), on: labelLayer, animate: animateRect)
        }
    }

    func revealLabel(rank: Int, duration: Double) {
        guard let labelLayer else { return }
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 0, 1]
        fade.keyTimes = [0, NSNumber(value: 0.14 + Double(min(rank, 8)) * 0.025), 1]
        fade.duration = duration * 0.91
        labelLayer.add(fade, forKey: "treemap.labelReveal")
    }

    func animateEntrance(rank: Int) {
        // Keep the measured layout in place. Only the presentation grows, and even
        // a dense folder finishes its stagger within the same short interval.
        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 0.48
        scale.toValue = 1.0
        scale.duration = TreemapMotion.entrance
        scale.beginTime = convertTime(CACurrentMediaTime(), from: nil) + TreemapMotion.entranceTime(rank) - TreemapMotion.entrance
        scale.fillMode = .backwards
        scale.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 0.65, 0.25, 1)
        add(scale, forKey: "treemap.entrance")
    }

    func pulse() {
        // Finish the entrance if the user clicks before the tile has fully appeared.
        removeAnimation(forKey: "treemap.entrance")
        removeAnimation(forKey: "treemap.repopulate")
        let pulse = CAKeyframeAnimation(keyPath: "transform.scale")
        pulse.values = [1.0, 0.985, 1.0]
        pulse.duration = 0.20
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        add(pulse, forKey: "treemap.pulse")
    }

    func popIntoCollection(in overlay: CALayer?) {
        cancelIconLoad()
        guard let overlay, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            removeFromSuperlayer()
            return
        }
        // The outgoing tile is no longer part of layout or hit testing. Its
        // neighbors can start expanding underneath the final burst immediately.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        overlay.addSublayer(self)
        MapEffects.pop(self, in: overlay)
        CATransaction.commit()
    }

    func repopulate(in canvas: CGRect) {
        removeAnimation(forKey: "treemap.entrance")
        MapEffects.repopulate(self, in: canvas)
    }

    func pulseCollectionDip() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        removeAnimation(forKey: "treemap.entrance")
        let dipOpacity = CAKeyframeAnimation(keyPath: "opacity")
        dipOpacity.values = [1.0, 0.36, 0.63]
        dipOpacity.keyTimes = [0, 0.32, 1]
        dipOpacity.duration = CollectionFlightAnimator.totalDuration
        dipOpacity.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        add(dipOpacity, forKey: "treemap.collectDip")

        let dipScale = CAKeyframeAnimation(keyPath: "transform.scale")
        dipScale.values = [1.0, 0.96, 1.0]
        dipScale.keyTimes = [0, 0.35, 1]
        dipScale.duration = 0.48
        dipScale.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        add(dipScale, forKey: "treemap.pulse")
    }

    private func rebuildLabelIfNeeded(
        tile: MapView.Tile,
        sizeLabel: String,
        scale: CGFloat,
        animate: Bool,
        previousCenter: CGPoint?,
        iconChanged: Bool
    ) {
        guard tile.hasRoomForLabel else {
            cancelIconLoad()
            iconIsFallback = false
            labelLayer?.removeFromSuperlayer()
            labelLayer = nil
            return
        }

        let spec = TreemapTileLabelLayer.Spec(
            name: tile.name,
            sizeLabel: sizeLabel,
            tileSize: tile.rect.size,
            waiting: tile.waiting
        )
        let iconSide = spec.iconSide
        let cachedIcon = spec.showIcon ? FileGlyph.cachedGlyphCGImage(for: tile.icon, side: iconSide) : nil
        let initialIcon = cachedIcon ?? (spec.showIcon ? FileGlyph.fallbackCGImage(for: tile.icon) : nil)

        let label: TreemapTileLabelLayer
        if let labelLayer {
            label = labelLayer
            TreemapMotion.setPosition(labelCenter(), on: label, animate: animate)
            if label.spec != spec {
                label.configure(spec: spec, iconCG: initialIcon)
                label.bounds = CGRect(origin: .zero, size: spec.boxSize)
                iconIsFallback = spec.showIcon && cachedIcon == nil
            } else if spec.showIcon && (iconChanged || (iconIsFallback && cachedIcon != nil)), let initialIcon {
                label.updateIcon(initialIcon)
                iconIsFallback = cachedIcon == nil
            } else if !spec.showIcon {
                iconIsFallback = false
            }
        } else {
            label = TreemapTileLabelLayer(spec: spec, iconCG: initialIcon, scale: scale)
            label.bounds = CGRect(origin: .zero, size: spec.boxSize)
            attachLabel(label)
            labelLayer = label
            iconIsFallback = spec.showIcon && cachedIcon == nil
            if let previousCenter {
                let position = labelCenter()
                let fromCenter: CGPoint = if labelOverlay != nil, let stage = superlayer?.superlayer {
                    convert(previousCenter, to: stage)
                } else {
                    previousCenter
                }
                if fromCenter != position {
                    TreemapMotion.animate(label, "position", from: fromCenter, to: position)
                }
                label.opacity = 0
                TreemapMotion.fade(label, to: 1, duration: 0.22)
            }
        }

        if spec.showIcon && cachedIcon == nil {
            let bucketSide: CGFloat = iconSide >= 32 ? 42 : 21
            if iconTask == nil || loadingIconSource != tile.icon || loadingIconBucket != bucketSide {
                iconTask?.cancel()
                loadingIconSource = tile.icon
                loadingIconBucket = bucketSide
                let source = tile.icon
                iconTask = Task { @MainActor [weak self] in
                    guard let cg = await FileGlyph.loadGlyphCGImage(for: source, side: iconSide),
                          !Task.isCancelled, let self, self.currentIcon == source else { return }
                    self.loadingIconSource = nil
                    self.loadingIconBucket = 0
                    self.iconTask = nil
                    self.iconIsFallback = false
                    self.labelLayer?.updateIcon(cg)
                }
            }
        } else {
            cancelIconLoad()
        }
    }
}

@MainActor
private final class TreemapTileLabelLayer: SilentLayer {
    struct Spec: @unchecked Sendable, Equatable {
        let name: String
        let sizeLabel: String
        let roomy: Bool
        let showIcon: Bool
        let iconSide: CGFloat
        let showSize: Bool
        let waiting: Bool
        let boxSize: CGSize
        let iconRect: CGRect
        let textBoxSize: CGSize
        let textCenter: CGPoint
        let nameRect: CGRect
        let sizeRect: CGRect
        let nameFontSize: CGFloat
        let sizeFontSize: CGFloat
        let nameLineBreakMode: NSLineBreakMode
        let nameAttr: NSAttributedString
        let sizeAttr: NSAttributedString?

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.name == rhs.name
                && lhs.sizeLabel == rhs.sizeLabel
                && lhs.roomy == rhs.roomy
                && lhs.showIcon == rhs.showIcon
                && lhs.iconSide == rhs.iconSide
                && lhs.showSize == rhs.showSize
                && lhs.waiting == rhs.waiting
                && lhs.boxSize == rhs.boxSize
                && lhs.iconRect == rhs.iconRect
                && lhs.textBoxSize == rhs.textBoxSize
                && lhs.textCenter == rhs.textCenter
                && lhs.nameRect == rhs.nameRect
                && lhs.sizeRect == rhs.sizeRect
                && lhs.nameFontSize == rhs.nameFontSize
                && lhs.sizeFontSize == rhs.sizeFontSize
                && lhs.nameLineBreakMode == rhs.nameLineBreakMode
        }

        func hasSameText(as other: Self) -> Bool {
            name == other.name
                && sizeLabel == other.sizeLabel
                && showSize == other.showSize
                && textBoxSize == other.textBoxSize
                && nameRect == other.nameRect
                && sizeRect == other.sizeRect
                && nameFontSize == other.nameFontSize
                && sizeFontSize == other.sizeFontSize
                && nameLineBreakMode == other.nameLineBreakMode
        }

        init(name: String, sizeLabel: String, tileSize: CGSize, waiting: Bool) {
            self.name = name
            self.sizeLabel = sizeLabel
            self.roomy = tileSize.width >= 170 && tileSize.height >= 145
            let compact = tileSize.height < 52
            let standardIcon = tileSize.width >= 147 && tileSize.height >= 99
            let pad: CGFloat = roomy ? 12 : (tileSize.width < 90 ? 3 : 7)
            self.showIcon = tileSize.width >= 76 && tileSize.height >= 56
            self.iconSide = roomy ? 42 : (standardIcon ? 24 : 16)
            let iconBottomPad: CGFloat = roomy ? 3 : 0
            let spacing: CGFloat = roomy ? 6 : (standardIcon ? 4 : 2)
            self.showSize = tileSize.height >= 44
            self.waiting = waiting

            let maxW = max(1, min(tileSize.width, 460) - pad * 2)
            self.nameFontSize = roomy ? 16 : (compact ? 11 : 12)
            let nameFont = NSFont.systemFont(ofSize: nameFontSize, weight: .semibold)
            self.nameLineBreakMode = roomy ? .byWordWrapping : .byTruncatingMiddle
            let namePara = NSMutableParagraphStyle()
            namePara.alignment = .center
            namePara.lineBreakMode = nameLineBreakMode
            let nameAttr = NSAttributedString(
                string: name,
                attributes: [
                    .font: nameFont,
                    .foregroundColor: AtlasColor.ivoryNS,
                    .paragraphStyle: namePara,
                ]
            )
            self.nameAttr = nameAttr

            let singleLineH = ceil(nameFont.ascender - nameFont.descender + max(1, nameFont.leading))
            let maxNameH = roomy ? (singleLineH * 2 + 2) : (singleLineH + 1)
            let measuredName = nameAttr.boundingRect(
                with: CGSize(width: maxW, height: maxNameH),
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
            )
            let nameH = min(maxNameH, ceil(measuredName.height))

            var sizeAttr: NSAttributedString?
            var sizeH: CGFloat = 0
            var sizeW: CGFloat = 0
            let resolvedSizeFontSize: CGFloat = roomy ? 13 : (maxW < 58 ? 9 : 11)
            self.sizeFontSize = resolvedSizeFontSize
            if showSize {
                let sizeFont = NSFont.monospacedDigitSystemFont(ofSize: resolvedSizeFontSize, weight: .medium)
                let sizePara = NSMutableParagraphStyle()
                sizePara.alignment = .center
                sizePara.lineBreakMode = .byTruncatingTail
                let attr = NSAttributedString(
                    string: sizeLabel,
                    attributes: [
                        .font: sizeFont,
                        .foregroundColor: AtlasColor.ivoryNS.withAlphaComponent(0.92),
                        .paragraphStyle: sizePara,
                    ]
                )
                sizeAttr = attr
                sizeH = ceil(sizeFont.ascender - sizeFont.descender + max(1, sizeFont.leading)) + 1
                sizeW = attr.boundingRect(
                    with: CGSize(width: maxW, height: sizeH),
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
                ).width
            }
            self.sizeAttr = sizeAttr

            // Size the text bitmap tightly to single-line content when the tile has spare width
            // so slight layout reflows glide the label without re-rasterizing CoreText.
            let fitsSingleLine = nameH <= singleLineH + 1
                && measuredName.width <= maxW - 8
                && sizeW <= maxW - 8
            let drawW = fitsSingleLine
                ? min(maxW, max(1, ceil(max(measuredName.width, sizeW)) + 8))
                : maxW

            var totalH: CGFloat = pad * 2 + nameH
            if showIcon { totalH += iconSide + iconBottomPad + spacing }
            if showSize { totalH += spacing + sizeH }

            let contentBoxW = ceil(max(showIcon ? iconSide : 0, drawW) + pad * 2)
            let boxW = fitsSingleLine
                ? min(tileSize.width, contentBoxW)
                : min(tileSize.width, maxW + pad * 2)
            let boxH = min(tileSize.height, ceil(totalH))
            self.boxSize = CGSize(width: boxW, height: boxH)

            var y = max(0, (boxH - (totalH - pad * 2)) * 0.5)
            if showIcon {
                self.iconRect = CGRect(x: (boxW - iconSide) * 0.5, y: y, width: iconSide, height: iconSide)
                y += iconSide + iconBottomPad + spacing
            } else {
                self.iconRect = .zero
            }
            let textOriginY = y
            self.nameRect = CGRect(x: 0, y: 0, width: drawW, height: nameH)
            let sizeY = nameH + spacing
            self.sizeRect = showSize ? CGRect(x: 0, y: sizeY, width: drawW, height: sizeH) : .zero
            let textH = max(1, showSize ? (sizeY + sizeH) : nameH)
            self.textBoxSize = CGSize(width: drawW, height: textH)
            self.textCenter = CGPoint(x: boxW * 0.5, y: textOriginY + textH * 0.5)
        }
    }

    private let iconLayer = SilentLayer()
    private var textLayer: TreemapTileTextLayer?
    private(set) var spec: Spec?
    private var spotlightActive = false
    private var targetTextOpacity: Float = 1

    init(spec: Spec, iconCG: CGImage?, scale: CGFloat) {
        self.spec = spec
        let text = TreemapTileTextLayer(spec: spec, scale: scale)
        self.textLayer = text
        super.init()
        contentsScale = scale
        isOpaque = false
        shadowColor = AtlasColor.canvasNS.cgColor
        shadowRadius = 2
        shadowOffset = .zero

        iconLayer.contentsGravity = .resizeAspect
        iconLayer.contentsScale = scale
        addSublayer(iconLayer)
        addSublayer(text)
        applyLayout(iconCG: iconCG)
    }

    override init(layer: Any) {
        super.init(layer: layer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func configure(spec: Spec, iconCG: CGImage?) {
        self.spec = spec
        textLayer?.configure(spec: spec)
        applyLayout(iconCG: iconCG)
    }

    func updateIcon(_ cg: CGImage) {
        iconLayer.contents = cg
    }

    func updateDisplayScale(_ scale: CGFloat) {
        contentsScale = scale
        iconLayer.contentsScale = scale
        textLayer?.contentsScale = scale
        textLayer?.setNeedsDisplay()
    }

    var centeredIconFrame: CGRect? {
        guard !iconLayer.isHidden else { return nil }
        return iconLayer.frame.offsetBy(dx: -bounds.midX, dy: -bounds.midY)
    }

    func setSpotlight(active: Bool, textOpacity: Float, duration: CFTimeInterval) {
        guard let spec, let textLayer else { return }
        let desiredTextOpacity: Float = active ? textOpacity : 1
        let activeChanged = spotlightActive != active
        spotlightActive = active

        if activeChanged {
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            let d = reduceMotion ? 0 : duration
            let iconTarget: CATransform3D
            if active && spec.showIcon {
                let shiftY: CGFloat = spec.roomy ? -3 : -1.5
                var t = CATransform3DMakeTranslation(0, shiftY, 0)
                t = CATransform3DScale(t, 1.26, 1.26, 1)
                iconTarget = t
            } else {
                iconTarget = CATransform3DIdentity
            }
            let textTarget: CATransform3D
            if active {
                let shiftY: CGFloat = spec.showIcon ? 2 : 0
                var t = CATransform3DMakeTranslation(0, shiftY, 0)
                t = CATransform3DScale(t, 0.78, 0.78, 1)
                textTarget = t
            } else {
                textTarget = CATransform3DIdentity
            }
            setTransform(iconTarget, on: iconLayer, duration: d)
            setTransform(textTarget, on: textLayer, duration: d)
        }

        if targetTextOpacity != desiredTextOpacity {
            targetTextOpacity = desiredTextOpacity
            TreemapMotion.fade(textLayer, to: desiredTextOpacity, duration: duration)
        }
    }

    private func setTransform(_ target: CATransform3D, on layer: CALayer, duration: CFTimeInterval) {
        let old = layer.presentation()?.transform ?? layer.transform
        layer.transform = target
        if duration > 0, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            TreemapMotion.animate(layer, "transform", from: NSValue(caTransform3D: old),
                                  to: NSValue(caTransform3D: target), duration: duration)
        } else {
            layer.removeAnimation(forKey: "treemap.transform")
        }
    }

    private func applyLayout(iconCG: CGImage?) {
        guard let spec, let textLayer else { return }
        iconLayer.isHidden = !spec.showIcon
        iconLayer.bounds = CGRect(origin: .zero, size: spec.iconRect.size)
        iconLayer.position = CGPoint(x: spec.iconRect.midX, y: spec.iconRect.midY)
        iconLayer.opacity = spec.waiting ? 0.62 : 1.0
        iconLayer.contents = iconCG

        textLayer.bounds = CGRect(origin: .zero, size: spec.textBoxSize)
        textLayer.position = spec.textCenter
        if spotlightActive {
            spotlightActive = false
            setSpotlight(active: true, textOpacity: targetTextOpacity, duration: 0)
        }
    }
}

private final class TreemapTileTextLayer: SilentLayer {
    private let stateLock: OSAllocatedUnfairLock<TreemapTileLabelLayer.Spec>

    init(spec: TreemapTileLabelLayer.Spec, scale: CGFloat) {
        self.stateLock = OSAllocatedUnfairLock(initialState: spec)
        super.init()
        contentsScale = scale
        isOpaque = false
        setNeedsDisplay()
    }

    override init(layer: Any) {
        let source = layer as! TreemapTileTextLayer
        stateLock = OSAllocatedUnfairLock(initialState: source.stateLock.withLock { $0 })
        super.init(layer: layer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func configure(spec: TreemapTileLabelLayer.Spec) {
        let changed = stateLock.withLock { current in
            let same = current.hasSameText(as: spec)
            current = spec
            return !same
        }
        if changed { setNeedsDisplay() }
    }

    override func draw(in ctx: CGContext) {
        let spec = stateLock.withLock { $0 }
        AtlasItemMenuHandler.drawFlipped(in: self, ctx: ctx) { _ in
            spec.nameAttr.draw(with: spec.nameRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            if let sizeAttr = spec.sizeAttr {
                sizeAttr.draw(with: spec.sizeRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            }
        }
    }
}

private final class TreemapRemainingLayer: SilentLayer {
    private let border = SilentShapeLayer()
    private let labelLayer = TreemapRemainingStatusLayer()

    init(scale: CGFloat) {
        super.init()
        backgroundColor = AtlasColor.railNS.withAlphaComponent(0.55).cgColor
        cornerRadius = 6

        border.fillColor = nil
        border.strokeColor = NSColor.white.withAlphaComponent(0.12).cgColor
        border.lineWidth = 1
        border.lineDashPattern = [3, 4]
        addSublayer(border)

        labelLayer.contentsScale = scale
        addSublayer(labelLayer)
    }

    override init(layer: Any) {
        super.init(layer: layer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func updateScale(_ scale: CGFloat) {
        labelLayer.contentsScale = scale
        labelLayer.setNeedsDisplay()
    }

    func update(frame: CGRect, animate: Bool = false) {
        let sizeChanged = bounds.size != frame.size
        TreemapMotion.setFrame(frame, on: self, animate: animate)
        let b = CGRect(origin: .zero, size: frame.size)
        if sizeChanged || !animate {
            TreemapMotion.setFrame(b, on: border, animate: animate)
        }
        if !animate {
            border.removeAnimation(forKey: "treemap.path")
        }
        if sizeChanged || border.path == nil {
            let path = CGPath(roundedRect: b.insetBy(dx: min(0.5, b.midX), dy: min(0.5, b.midY)),
                              cornerWidth: 6, cornerHeight: 6, transform: nil)
            let oldPath = animate ? border.presentation()?.path ?? border.path : nil
            border.path = path
            if animate { TreemapMotion.animate(border, "path", from: oldPath, to: path) }
        }
        if frame.width >= 112 {
            let wasHidden = labelLayer.isHidden
            labelLayer.isHidden = false
            let w: CGFloat = 104
            let h: CGFloat = 18
            TreemapMotion.setFrame(
                CGRect(x: (frame.width - w) * 0.5, y: (frame.height - h) * 0.5, width: w, height: h),
                on: labelLayer,
                animate: animate && !wasHidden
            )
        } else {
            labelLayer.removeAnimation(forKey: "treemap.position")
            labelLayer.removeAnimation(forKey: "treemap.bounds")
            labelLayer.isHidden = true
        }
    }
}

private final class TreemapRemainingStatusLayer: SilentLayer {
    override init() {
        super.init()
        isOpaque = false
        setNeedsDisplay()
    }

    override init(layer: Any) {
        super.init(layer: layer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func draw(in ctx: CGContext) {
        AtlasItemMenuHandler.drawFlipped(in: self, ctx: ctx) { _ in
            let attr = NSAttributedString(
                string: "Still scanning",
                attributes: [
                    .font: NSFont.systemFont(ofSize: 11, weight: .medium),
                    .foregroundColor: AtlasColor.secondaryNS,
                ]
            )
            let textSz = attr.size()
            let sym = AtlasItemMenuHandler.tintedSymbolImage(
                named: "waveform",
                pointSize: 11,
                weight: .medium,
                color: AtlasColor.secondaryNS
            )
            let symW = sym?.size.width ?? 0
            let totalW = (sym != nil ? symW + 5 : 0) + textSz.width
            var x = max(0, (bounds.width - totalW) * 0.5)
            if let sym {
                let sy = (bounds.height - sym.size.height) * 0.5
                sym.draw(in: NSRect(x: x, y: sy, width: sym.size.width, height: sym.size.height),
                         from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                x += symW + 5
            }
            attr.draw(at: NSPoint(x: x, y: (bounds.height - textSz.height) * 0.5))
        }
    }
}
