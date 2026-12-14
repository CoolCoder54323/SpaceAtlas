import AppKit
import AtlasCore
import SwiftUI

struct MapPointerTracking: NSViewRepresentable {
    let changed: (CGPoint?) -> Void

    func makeNSView(context: Context) -> TrackingView { TrackingView() }

    func updateNSView(_ view: TrackingView, context: Context) {
        view.changed = changed
    }

    final class TrackingView: NSView {
        var changed: ((CGPoint?) -> Void)?
        private var tracking: NSTrackingArea?

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(rect: .zero,
                                      options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
                                      owner: self, userInfo: nil)
            addTrackingArea(area)
            tracking = area
        }

        override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
        override func mouseExited(with event: NSEvent) { changed?(nil) }

        override func mouseMoved(with event: NSEvent) {
            changed?(convert(event.locationInWindow, from: nil))
        }
    }
}

struct FolderPeekRequest: Equatable, Sendable {
    let url: URL
    let identity: FileIdentity

    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [(request: FolderPeekRequest, listing: FolderPeekListing)] = []

        func get(_ request: FolderPeekRequest) -> FolderPeekListing? {
            lock.lock()
            defer { lock.unlock() }
            return entries.first { $0.request == request }?.listing
        }

        func set(_ listing: FolderPeekListing, for request: FolderPeekRequest) {
            lock.lock()
            defer { lock.unlock() }
            entries.removeAll { $0.request == request }
            entries.append((request, listing))
            if entries.count > 24 { entries.removeFirst() }
        }
    }

    private static let cache = Cache()

    func cached() -> FolderPeekListing? {
        Self.cache.get(self)
    }

    func load(previewLimit: Int? = nil) async -> FolderPeekListing? {
        if previewLimit == nil, let hit = Self.cache.get(self) { return hit }
        let worker = Task.detached(priority: .utility) { () -> FolderPeekListing? in
            guard let scan = try? DiskScanner.previewFolder(url, expectedDirectory: identity,
                                                            limit: previewLimit ?? 32) else { return nil }
            let sorted = scan.nodes[0].children.sorted { lhs, rhs in
                let first = scan.nodes[lhs]
                let second = scan.nodes[rhs]
                if first.name.hasPrefix(".") != second.name.hasPrefix(".") { return !first.name.hasPrefix(".") }
                return first.name.localizedStandardCompare(second.name) == .orderedAscending
            }
            return FolderPeekListing(scan: scan, orderedIndices: sorted)
        }
        let result = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
        if previewLimit == nil, let result { Self.cache.set(result, for: self) }
        return result
    }
}

struct FolderPeekListing: Sendable {
    let scan: ScanResult
    let orderedIndices: [Int]

    // Reserve a row for a dotfile when the shallow sample contains one.
    func previewIndices(limit: Int) -> [Int] {
        var indices = Array(orderedIndices.prefix(limit))
        if !indices.isEmpty, let hidden = orderedIndices.first(where: { scan.nodes[$0].name.hasPrefix(".") }),
           !indices.contains(hidden) {
            indices[indices.count - 1] = hidden
        }
        return indices
    }
}

@Observable @MainActor
final class TilePreviewAperture {
    struct Spotlight: Equatable {
        let rect: CGRect
        let center: UnitPoint
        let radius: CGFloat
    }

    var spotlight: Spotlight?
    var foregroundIcon: CGRect?
    var showsFullCard = false
}

// Both hover and click use the same live, non-interactive grid.
final class TilePreviewHost: NSHostingView<TilePreview> {
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    var isSpotlight: Bool { !rootView.aperture.showsFullCard }

    func positionSpotlight(over tile: CGRect, at point: CGPoint, radius: CGFloat) {
        guard tile.width > 0, tile.height > 0 else { return }
        let aperture = rootView.aperture
        let spot = TilePreviewAperture.Spotlight(
            rect: tile.offsetBy(dx: -frame.minX, dy: -frame.minY),
            center: UnitPoint(x: (point.x - tile.minX) / tile.width, y: (point.y - tile.minY) / tile.height),
            radius: radius
        )
        if aperture.spotlight != spot { aperture.spotlight = spot }
        if aperture.showsFullCard { aperture.showsFullCard = false }
    }

    func revealFullCard(from point: CGPoint, duration: CFTimeInterval) {
        let aperture = rootView.aperture
        guard !aperture.showsFullCard else { return }
        // A fast click can beat the hover listing. Seed the iris at the press
        // even in that case, including when the compact card moved above its tile.
        if aperture.spotlight == nil {
            positionSpotlight(over: frame, at: point, radius: 12)
            layoutSubtreeIfNeeded()
        }
        withAnimation(duration > 0 ? .timingCurve(0.21, 0.76, 0.27, 1, duration: duration) : nil) {
            aperture.showsFullCard = true
        }
    }
}

struct TilePreview: View {
    let title: String
    let listing: FolderPeekListing
    let sizeLabel: String
    let sizes: [Int: String]
    let metric: SizeMetric
    let aperture: TilePreviewAperture
    let showOpenHint: Bool

    var body: some View {
        FolderPeek(title: title, listing: listing, sizeLabel: sizeLabel, sizes: sizes,
                   showHeader: aperture.showsFullCard, showOpenHint: showOpenHint,
                   foregroundIcon: aperture.showsFullCard ? nil : aperture.foregroundIcon)
            .foregroundStyle(AtlasColor.ivory)
            .background {
                LinearGradient(colors: [AtlasColor.panel, AtlasColor.canvas],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                AtlasGrain().opacity(0.55)
            }
            .overlay {
                PreviewIris(spot: aperture.spotlight, progress: aperture.showsFullCard ? 1 : 0, highlight: true)
            }
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(AtlasColor.gold.opacity(0.85), lineWidth: 1.5)
            }
            .mask { PreviewIris(spot: aperture.spotlight, progress: aperture.showsFullCard ? 1 : 0) }
            .environment(\.colorScheme, .dark)
            .allowsHitTesting(false)
    }
}

/// The hover lens and the edge of the pinned preview share the same center.
/// Only the radius animates, so pointer movement never lags behind the mouse.
private struct PreviewIris: View, Animatable {
    let spot: TilePreviewAperture.Spotlight?
    var progress: CGFloat
    var highlight = false

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        GeometryReader { proxy in
            if progress >= 1 {
                if !highlight { Color.white }
            } else if let spot {
                let canvas = proxy.size
                let x = spot.rect.minX + spot.rect.width * spot.center.x
                let y = spot.rect.minY + spot.rect.height * spot.center.y
                let far = hypot(max(x, canvas.width - x), max(y, canvas.height - y))
                let radius = spot.radius + (far * 1.15 - spot.radius) * progress
                let center = UnitPoint(x: x / max(1, canvas.width), y: y / max(1, canvas.height))
                if highlight {
                    RadialGradient(stops: [
                        .init(color: .clear, location: 0.67),
                        .init(color: AtlasColor.gold.opacity(0.68), location: 0.88),
                        .init(color: .clear, location: 1)
                    ], center: center, startRadius: 0, endRadius: radius)
                    .opacity(sin(Double.pi * Double(progress)))
                } else {
                    RadialGradient(stops: [
                        .init(color: .white, location: 0),
                        .init(color: .white, location: 0.48 + progress * 0.40),
                        .init(color: .white.opacity(0.45), location: 0.79 + progress * 0.16),
                        .init(color: .clear, location: 1)
                    ], center: center, startRadius: 0, endRadius: radius)
                    .mask {
                        // Compact hover hosts can be wider than the actual tile.
                        RoundedRectangle(cornerRadius: 6)
                            .frame(width: spot.rect.width + (canvas.width - spot.rect.width) * progress,
                                   height: spot.rect.height + (canvas.height - spot.rect.height) * progress)
                            .position(x: spot.rect.midX + (canvas.width * 0.5 - spot.rect.midX) * progress,
                                      y: spot.rect.midY + (canvas.height * 0.5 - spot.rect.midY) * progress)
                    }
                }
            }
        }
    }
}

struct FolderPeek: View {
    let title: String
    let listing: FolderPeekListing

    var sizeLabel: String? = nil
    var sizes: [Int: String] = [:]
    var showHeader = true
    var showOpenHint = true
    var foregroundIcon: CGRect?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    private static let gridSpace = "folderPreviewGrid"

    var body: some View {
        GeometryReader { geometry in
            let columns = geometry.size.width >= 314 && (listing.orderedIndices.count > 4 || geometry.size.height < 186) ? 3 : 2
            let rows = geometry.size.height >= 204 ? 2 : 1
            let entries = listing.previewIndices(limit: columns * rows)
            let rowCount = max(1, (entries.count + columns - 1) / columns)
            let roomy = geometry.size.height >= 225 && geometry.size.width >= 210
            VStack(spacing: 7) {
                if showHeader {
                    HStack(spacing: 6) {
                        if sizeLabel != nil {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(AtlasColor.gold)
                        }
                        Text(verbatim: title)
                            .font(.system(size: roomy ? 14 : 12, weight: .semibold))
                            .truncationMode(.middle)
                        Spacer(minLength: 0)
                        if let sizeLabel {
                            Text(sizeLabel).monospacedDigit()
                                .font(.system(size: roomy ? 12 : 10, weight: .medium))
                                .foregroundStyle(AtlasColor.gold)
                                .layoutPriority(1)
                        }
                    }
                    .lineLimit(1)
                }
                if entries.isEmpty {
                    Text("Empty folder")
                        .font(.system(size: 11))
                        .foregroundStyle(AtlasColor.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ForEach(0..<rowCount, id: \.self) { row in
                        let start = row * columns
                        let end = min(start + columns, entries.count)
                        HStack(spacing: 5) {
                            ForEach(start..<end, id: \.self) { position in
                                entry(entries[position], roomy: roomy, rank: position)
                            }
                        }
                    }
                }
                if showHeader, sizeLabel != nil {
                    HStack(spacing: 5) {
                        Text("PREVIEW").tracking(0.9).font(.system(size: 9, weight: .bold))
                            .foregroundStyle(AtlasColor.gold)
                        Spacer(minLength: 0)
                        if showOpenHint, geometry.size.width >= 190 {
                            Text("Click again to open")
                                .font(.system(size: roomy ? 11 : 9, weight: .medium))
                            Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold))
                        }
                    }
                    .lineLimit(1).foregroundStyle(AtlasColor.ivory)
                    .transition(.opacity.combined(with: .offset(y: 5)))
                } else if listing.orderedIndices.count > entries.count {
                    Text("More items inside")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(AtlasColor.secondary)
                }
            }
            .padding(8)
        }
        .coordinateSpace(name: Self.gridSpace)
        .onAppear { appeared = true }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func entry(_ index: Int, roomy: Bool, rank: Int) -> some View {
        let node = listing.scan.nodes[index]
        let accent = sizeLabel == nil ? Color.white : AtlasRankGradient.forRank(rank).primaryColor
        let glyphSize: CGFloat = roomy ? 30 : 19
        return Color.clear
            .overlay {
                GeometryReader { geometry in
                    let frame = geometry.frame(in: .named(Self.gridSpace))
                    let offset = Self.iconOffset(in: frame, avoiding: foregroundIcon, glyphSize: glyphSize,
                                                 hasSize: roomy && sizes[index] != nil)
                    VStack(spacing: roomy ? 5 : 3) {
                        FileGlyph(source: FileAppearance(node, url: listing.scan.url(for: index)).icon, size: glyphSize)
                        Text(verbatim: node.name)
                            .font(.system(size: roomy ? 11 : 9, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if roomy, let size = sizes[index] {
                            Text(size).font(.system(size: 11, weight: .medium))
                                .monospacedDigit().foregroundStyle(AtlasColor.ivory.opacity(0.8)).lineLimit(1)
                        }
                    }
                    .frame(width: max(glyphSize, geometry.size.width - 6 - 2 * abs(offset.width)),
                           height: geometry.size.height)
                    .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
                    .offset(appeared ? offset : .zero)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.72), value: appeared ? offset : .zero)
                }
            }
            .background(LinearGradient(colors: [accent.opacity(sizeLabel == nil ? 0.11 : 0.33), .white.opacity(0.04)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.white.opacity(0.14)) }
            .scaleEffect(showHeader ? 1 : 0.96)
            .animation(reduceMotion ? nil : .spring(duration: 0.4, bounce: 0.24).delay(Double(rank) * 0.035),
                       value: showHeader)
    }

    static func iconOffset(in entry: CGRect, avoiding foreground: CGRect?, glyphSize: CGFloat, hasSize: Bool) -> CGSize {
        guard let foreground else { return .zero }
        let clearance = foreground.insetBy(dx: -8, dy: -6)
        let blockHeight = glyphSize + (hasSize ? 35 : 17)
        let icon = CGRect(x: entry.midX - glyphSize / 2, y: entry.midY - blockHeight / 2,
                          width: glyphSize, height: glyphSize)
        guard clearance.intersects(icon) else { return .zero }

        let left = max(clearance.minX - icon.maxX, entry.minX + 8 - icon.minX)
        let right = min(clearance.maxX - icon.minX, entry.maxX - 8 - icon.maxX)
        let dx = icon.midX < clearance.midX ? min(0, left) : max(0, right)
        if !clearance.intersects(icon.offsetBy(dx: dx, dy: 0)) { return CGSize(width: dx, height: 0) }

        let below = clearance.maxY - icon.minY
        if entry.midY + blockHeight / 2 + below <= entry.maxY - 5 { return CGSize(width: 0, height: below) }
        let above = clearance.minY - icon.maxY
        if icon.minY + above >= entry.minY + 5 { return CGSize(width: 0, height: above) }
        return CGSize(width: dx, height: 0)
    }
}
