import AppKit
import AtlasCore
import os
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

struct FileAppearance {
    let icon: FileGlyph.Source
    let color: Color
    let rgb: UInt32

    private struct CachedFileStyle: Sendable {
        let type: UTType
        let color: Color
        let symbol: String?
        let rgb: UInt32
    }

    private static let styleCache = OSAllocatedUnfairLock(initialState: [String: CachedFileStyle]())

    init(_ item: ScanNode, url: @autoclosure () -> URL) {
        self.init(name: item.name, kind: item.kind, url: url())
    }

    init(name: String, kind: ItemKind, url: @autoclosure () -> URL) {
        let suffix = Self.pathExtension(of: name)
        switch kind {
        case .directory where suffix.caseInsensitiveCompare("app") == .orderedSame:
            icon = .application(url())
            rgb = 0x756044
            color = Color(rgb: rgb)
        case .directory:
            icon = .type(.folder)
            // Rank-neutral base tone; rank-aware callers use AtlasRankGradient.forItem.
            rgb = AtlasRankGradient.forRank(AtlasRankGradient.neutralRank).primaryRGB
            color = Color(rgb: rgb)
        case .link:
            icon = .symbol("link")
            rgb = 0x655A47
            color = Color(rgb: rgb)
        case .unavailable:
            icon = .symbol("exclamationmark.circle")
            rgb = 0x654B48
            color = Color(rgb: rgb)
        case .file:
            let cached = Self.cachedFileStyle(forExtension: suffix)
            icon = .type(cached.type)
            rgb = cached.rgb
            color = cached.color
        }
    }

    private static func pathExtension(of name: String) -> String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        let after = name.index(after: dot)
        guard after < name.endIndex else { return "" }
        return String(name[after...])
    }

    private static func cachedFileStyle(forExtension ext: String) -> CachedFileStyle {
        let key = ext.lowercased()
        if let hit = styleCache.withLock({ $0[key] }) { return hit }
        let type = key.isEmpty ? .data : (UTType(filenameExtension: key) ?? .data)
        let resolved = computeStyle(for: type)
        let entry = CachedFileStyle(type: type, color: resolved.color, symbol: resolved.symbol, rgb: resolved.rgb)
        styleCache.withLock { cache in
            if cache.count > 512 { cache.removeAll(keepingCapacity: true) }
            cache[key] = entry
        }
        return entry
    }

    private static let fileStyles: [(type: UTType, color: UInt32, symbol: String)] = [
        (.image, 0x287773, "photo"),
        (.movie, 0x51538E, "play.fill"),
        (.audio, 0x80517E, "waveform"),
        (.archive, 0x775542, "archivebox.fill"),
        (.pdf, 0x895057, "doc.text"),
        (.sourceCode, 0x3C725C, "chevron.left.forwardslash.chevron.right"),
        (.text, 0x425A71, "text.alignleft"),
    ]

    private static func computeStyle(for type: UTType) -> (color: Color, symbol: String?, rgb: UInt32) {
        let style = fileStyles.first { type.conforms(to: $0.type) }
        let rgb = style?.color ?? 0x4C535D
        return (Color(rgb: rgb), style?.symbol, rgb)
    }

    static func style(for type: UTType) -> (color: Color, symbol: String?) {
        let s = computeStyle(for: type)
        return (s.color, s.symbol)
    }

    static func styleRGB(for type: UTType) -> (rgb: UInt32, symbol: String?) {
        let s = computeStyle(for: type)
        return (s.rgb, s.symbol)
    }
}

/// Curated, size-rank driven multi-stop gradients. Deterministic: no name hashing.
struct AtlasRankGradient: Equatable, Sendable {
    let stops: [UInt32]
    let borderRGB: UInt32
    let borderAlpha: CGFloat

    init(stops: [UInt32], borderRGB: UInt32, borderAlpha: CGFloat) {
        self.stops = stops.isEmpty ? [0x2D3B44, 0x1E282F, 0x141B20] : stops
        self.borderRGB = borderRGB
        self.borderAlpha = borderAlpha
    }

    var primaryRGB: UInt32 { stops[0] }

    var nsColors: [NSColor] { stops.map { Self.nsColor($0, alpha: 1) } }

    var cgColors: [CGColor] { nsColors.map(\.cgColor) }

    var surfaceColors: [CGColor] {
        nsColors.map { $0.withAlphaComponent(0.99).cgColor }
    }

    var borderCGColor: CGColor { Self.nsColor(borderRGB, alpha: borderAlpha).cgColor }

    var primaryColor: Color { Color(rgb: primaryRGB) }

    // MARK: Palette

    /// First tail rank; used where no size rank is known.
    static let neutralRank = 6

    static let waiting = AtlasRankGradient(stops: [0x1E2B32, 0x172127, 0x11181D], borderRGB: 0xFFFFFF, borderAlpha: 0.10)
    static let other = AtlasRankGradient(stops: [0x29353C, 0x1E272D, 0x161D22], borderRGB: 0xFFFFFF, borderAlpha: 0.12)
    static let unavailable = AtlasRankGradient(stops: [0x6A3A3D, 0x4C282B, 0x321A1D], borderRGB: 0xD47A7A, borderAlpha: 0.24)

    private static let ranked: [AtlasRankGradient] = [
        AtlasRankGradient(stops: [0xD99D48, 0xA8632A, 0x6C371E], borderRGB: 0xF1CA78, borderAlpha: 0.48),
        AtlasRankGradient(stops: [0xC76058, 0x87384A, 0x441F3B], borderRGB: 0xF09B82, borderAlpha: 0.28),
        AtlasRankGradient(stops: [0x31988E, 0x186273, 0x0B2C48], borderRGB: 0x6CD6CA, borderAlpha: 0.24),
        AtlasRankGradient(stops: [0x467FCD, 0x284E8D, 0x132554], borderRGB: 0x7FB3EA, borderAlpha: 0.21),
        AtlasRankGradient(stops: [0x655B9D, 0x433B6F, 0x262245], borderRGB: 0xA39AE0, borderAlpha: 0.20),
        AtlasRankGradient(stops: [0x5D7D4B, 0x3D5632, 0x23341E], borderRGB: 0x9BC184, borderAlpha: 0.18),
    ]

    private static let tailStart: [UInt32] = [0x3B5868, 0x263A46, 0x192730]
    private static let tailEnd: [UInt32] = [0x2D3B44, 0x1E282F, 0x141B20]

    static func forRank(_ rank: Int, count: Int = 12, share: Double = 0) -> AtlasRankGradient {
        let rank = max(0, rank)
        if rank < ranked.count { return ranked[rank] }
        // Smooth tail: progress through remaining ranks, nudged brighter by share.
        let tailCount = max(1, count - ranked.count)
        let progress = min(1, Double(rank - ranked.count) / Double(tailCount))
        let shareLift = min(1, max(0, share)) * 0.6
        let t = min(1, max(0, progress - shareLift))
        let stops = zip(tailStart, tailEnd).map { mix($0, $1, t) }
        let borderAlpha = CGFloat(0.16 - 0.06 * t)
        return AtlasRankGradient(stops: stops, borderRGB: 0xFFFFFF, borderAlpha: borderAlpha)
    }

    static func forItem(
        rank: Int,
        count: Int,
        share: Double,
        kind: ItemKind,
        isOther: Bool = false,
        isWaiting: Bool = false
    ) -> AtlasRankGradient {
        if isWaiting { return waiting }
        if isOther { return other }
        if kind == .unavailable { return unavailable }
        return forRank(rank, count: count, share: share)
    }

    static func sunburstChild(
        branchGradient: AtlasRankGradient,
        depth: Int,
        siblingRank: Int
    ) -> AtlasRankGradient {
        let depth = min(3, max(1, depth))
        let sibling = max(0, siblingRank)
        // Deeper rings and smaller siblings recede toward the canvas; largest child keeps more energy.
        let depthFade = 0.16 * Double(depth)
        let siblingFade = min(0.24, 0.05 * Double(sibling))
        let toCanvas = min(0.62, depthFade + siblingFade)
        let lift = sibling == 0 ? 0.08 : 0
        let canvas: UInt32 = 0x141719
        let stops = branchGradient.stops.map { stop -> UInt32 in
            let receded = mix(stop, canvas, toCanvas)
            return lift > 0 ? mix(receded, 0xFFFFFF, lift) : receded
        }
        let alpha = max(0.08, branchGradient.borderAlpha * (1 - 0.22 * CGFloat(depth)) - 0.02 * CGFloat(min(sibling, 4)))
        return AtlasRankGradient(stops: stops, borderRGB: branchGradient.borderRGB, borderAlpha: alpha)
    }

    // MARK: Helpers

    private static func mix(_ a: UInt32, _ b: UInt32, _ t: Double) -> UInt32 {
        let t = min(1, max(0, t))
        func channel(_ shift: UInt32) -> UInt32 {
            let ca = Double((a >> shift) & 0xFF)
            let cb = Double((b >> shift) & 0xFF)
            return UInt32((ca + (cb - ca) * t).rounded()) & 0xFF
        }
        return (channel(16) << 16) | (channel(8) << 8) | channel(0)
    }

    static func nsColor(_ rgb: UInt32, alpha: CGFloat) -> NSColor {
        NSColor(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255,
                green: CGFloat((rgb >> 8) & 0xFF) / 255,
                blue: CGFloat(rgb & 0xFF) / 255,
                alpha: alpha)
    }
}

struct FileGlyph: View, @MainActor Equatable {
    enum Source: Equatable, Sendable {
        case type(UTType)
        case application(URL)
        case symbol(String)
    }

    let source: Source
    let size: CGFloat

    static func == (lhs: FileGlyph, rhs: FileGlyph) -> Bool {
        lhs.source == rhs.source && lhs.size == rhs.size
    }

    private static let icons: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 512
        return cache
    }()

    nonisolated static let genericAppIcon: NSImage = rasterize(NSWorkspace.shared.icon(for: .applicationBundle), side: 64)
    nonisolated static let genericFileIcon: NSImage = rasterize(NSWorkspace.shared.icon(for: .data), side: 64)

    static let folderRowIcon: NSImage = makeFolderIcon(side: 21)
    static let folderTileIcon: NSImage = makeFolderIcon(side: 42)

    private static func makeFolderIcon(side: CGFloat) -> NSImage {
        let pixelSide = Int(side * 2)
        let cfg = NSImage.SymbolConfiguration(pointSize: side * 1.72, weight: .regular)
        guard let cgSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: pixelSide, height: pixelSide, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: cgSpace,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
              let symbol = NSImage(systemSymbolName: "folder.fill", accessibilityDescription: nil)?
                  .withSymbolConfiguration(cfg) else {
            return NSWorkspace.shared.icon(for: .folder)
        }
        var symRect = NSRect(origin: .zero, size: symbol.size)
        if let cgMask = symbol.cgImage(forProposedRect: &symRect, context: nil, hints: nil) {
            let drawRect = CGRect(
                x: (CGFloat(pixelSide) - symRect.width) / 2,
                y: (CGFloat(pixelSide) - symRect.height) / 2,
                width: symRect.width,
                height: symRect.height
            )
            ctx.clip(to: drawRect, mask: cgMask)
            let colors = [
                NSColor(srgbRed: 0x53 / 255.0, green: 0x86 / 255.0, blue: 0xB4 / 255.0, alpha: 1).cgColor,
                NSColor(srgbRed: 0xB7 / 255.0, green: 0xDD / 255.0, blue: 0xF6 / 255.0, alpha: 1).cgColor,
            ] as CFArray
            if let gradient = CGGradient(colorsSpace: cgSpace, colors: colors, locations: [0, 1]) {
                ctx.drawLinearGradient(gradient,
                                       start: CGPoint(x: drawRect.midX, y: drawRect.minY),
                                       end: CGPoint(x: drawRect.midX, y: drawRect.maxY), options: [])
            }
        }
        guard let cg = ctx.makeImage() else { return NSWorkspace.shared.icon(for: .folder) }
        return NSImage(cgImage: cg, size: NSSize(width: side, height: side))
    }

    nonisolated private static func rasterize(_ source: NSImage, side: CGFloat) -> NSImage {
        let pixelSide = Int(side * 2)
        guard let cgSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: pixelSide, height: pixelSide, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: cgSpace,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else {
            return source
        }
        let graphics = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        source.draw(in: NSRect(x: 0, y: 0, width: pixelSide, height: pixelSide))
        NSGraphicsContext.restoreGraphicsState()
        guard let cg = ctx.makeImage() else { return source }
        return NSImage(cgImage: cg, size: NSSize(width: side, height: side))
    }

    nonisolated private static func rasterizeBadgedType(_ source: NSImage, rgb: UInt32, symbol: String?, side: CGFloat) -> NSImage {
        let pixelSide = Int(side * 2)
        guard let cgSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: pixelSide, height: pixelSide, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: cgSpace,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else {
            return source
        }
        let graphics = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        source.draw(in: NSRect(x: 0, y: 0, width: pixelSide, height: pixelSide))
        if let symbol, side >= 15 {
            let badgeW = CGFloat(pixelSide) * 0.45
            let badgeH = CGFloat(pixelSide) * 0.40
            let badgeRect = NSRect(x: CGFloat(pixelSide) - badgeW, y: 0, width: badgeW, height: badgeH)
            let radius = CGFloat(pixelSide) * 0.08
            let bgColor = NSColor(srgbRed: Double((rgb >> 16) & 255) / 255,
                                  green: Double((rgb >> 8) & 255) / 255,
                                  blue: Double(rgb & 255) / 255, alpha: 1)
            bgColor.setFill()
            NSBezierPath(roundedRect: badgeRect, xRadius: radius, yRadius: radius).fill()
            let symConfig = NSImage.SymbolConfiguration(pointSize: max(12, CGFloat(pixelSide) * 0.23), weight: .semibold)
            if let symImg = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(symConfig) {
                let tinted = NSImage(size: symImg.size, flipped: false) { r in
                    symImg.draw(in: r)
                    NSColor.white.set()
                    r.fill(using: .sourceAtop)
                    return true
                }
                let sw = symImg.size.width
                let sh = symImg.size.height
                tinted.draw(in: NSRect(x: badgeRect.midX - sw / 2, y: badgeRect.midY - sh / 2, width: sw, height: sh))
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let cg = ctx.makeImage() else { return source }
        return NSImage(cgImage: cg, size: NSSize(width: side, height: side))
    }

    static func prewarmCommonIcons() {
        let extensions = ["swift", "py", "js", "ts", "tsx", "json", "md", "txt", "yml", "yaml", "sh", "html", "css", "png", "jpg", "pdf", "zip", "db", "lock", "plist"]
        var types: [UTType] = [.data, .plainText, .sourceCode, .json, .image, .movie, .audio, .archive, .pdf]
        for ext in extensions {
            if let t = UTType(filenameExtension: ext) { types.append(t) }
        }
        let missing = types.filter { icons.object(forKey: "type:\($0.identifier)" as NSString) == nil }
        guard !missing.isEmpty else { return }
        Task { @MainActor in
            let loaded = await Task.detached(priority: .utility) {
                _ = FileGlyph.genericAppIcon
                _ = FileGlyph.genericFileIcon
                return missing.map { type -> (String, NSImage, NSImage) in
                    let raw = NSWorkspace.shared.icon(for: type)
                    let style = FileAppearance.styleRGB(for: type)
                    return (type.identifier, rasterize(raw, side: 64), rasterizeBadgedType(raw, rgb: style.rgb, symbol: style.symbol, side: 21))
                }
            }.value
            _ = Self.folderRowIcon
            _ = Self.folderTileIcon
            for (identifier, baseImage, badgedRow) in loaded {
                icons.setObject(baseImage, forKey: "type:\(identifier)" as NSString)
                icons.setObject(badgedRow, forKey: "rowtype:\(identifier)" as NSString)
            }
        }
    }

    static func symbolRowIcon(named name: String, size: CGFloat = 21) -> NSImage {
        let key = "sym:\(name):\(Int(size))" as NSString
        if let hit = icons.object(forKey: key) { return hit }
        let gold = NSColor(srgbRed: 0xF1 / 255.0, green: 0xCA / 255.0, blue: 0x78 / 255.0, alpha: 1)
        let cfg = NSImage.SymbolConfiguration(pointSize: size * 0.66, weight: .medium)
        let raw = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) ?? NSImage()
        let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let sw = raw.size.width
            let sh = raw.size.height
            let r = NSRect(x: (rect.width - sw) / 2, y: (rect.height - sh) / 2, width: sw, height: sh)
            raw.draw(in: r)
            gold.set()
            r.fill(using: .sourceAtop)
            return true
        }
        let baked = rasterize(img, side: size)
        icons.setObject(baked, forKey: key)
        return baked
    }

    static func cachedRowImage(for source: Source) -> NSImage? {
        cachedGlyphImage(for: source, side: 21)
    }

    static func cachedGlyphImage(for source: Source, side: CGFloat) -> NSImage? {
        let bucket = side >= 32 ? 42 : 21
        switch source {
        case .type(let type) where type == .folder:
            return bucket >= 32 ? folderTileIcon : folderRowIcon
        case .type(let type):
            return icons.object(forKey: "\(bucket)type:\(type.identifier)" as NSString)
                ?? (bucket == 21 ? icons.object(forKey: "rowtype:\(type.identifier)" as NSString) : nil)
        case .application(let url):
            return icons.object(forKey: "app:\(url.path)" as NSString)
        case .symbol(let name):
            return symbolRowIcon(named: name, size: CGFloat(bucket))
        }
    }

    static func cachedGlyphCGImage(for source: Source, side: CGFloat) -> CGImage? {
        cachedGlyphImage(for: source, side: side)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    static func fallbackCGImage(for source: Source) -> CGImage? {
        switch source {
        case .application:
            return genericAppIcon.cgImage(forProposedRect: nil, context: nil, hints: nil)
        case .type(let type) where type == .folder:
            return folderTileIcon.cgImage(forProposedRect: nil, context: nil, hints: nil)
        case .symbol(let name):
            return symbolRowIcon(named: name, size: 42).cgImage(forProposedRect: nil, context: nil, hints: nil)
        default:
            return genericFileIcon.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
    }

    static func loadRowImage(for source: Source) async -> NSImage {
        await loadGlyphImage(for: source, side: 21)
    }

    static func loadGlyphCGImage(for source: Source, side: CGFloat) async -> CGImage? {
        await loadGlyphImage(for: source, side: side).cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    static func loadGlyphImage(for source: Source, side: CGFloat) async -> NSImage {
        if let cached = cachedGlyphImage(for: source, side: side) { return cached }
        let bucket = side >= 32 ? 42 : 21
        switch source {
        case .type(let type):
            let style = FileAppearance.styleRGB(for: type)
            let baseCached = icons.object(forKey: "type:\(type.identifier)" as NSString)
            let (base, badged) = await Task.detached(priority: .userInitiated) {
                let raw = baseCached ?? NSWorkspace.shared.icon(for: type)
                let bakedBase = baseCached ?? rasterize(raw, side: 64)
                return (bakedBase, rasterizeBadgedType(raw, rgb: style.rgb, symbol: style.symbol, side: CGFloat(bucket)))
            }.value
            if baseCached == nil { icons.setObject(base, forKey: "type:\(type.identifier)" as NSString) }
            if bucket == 21 {
                icons.setObject(badged, forKey: "rowtype:\(type.identifier)" as NSString)
            } else {
                icons.setObject(badged, forKey: "\(bucket)type:\(type.identifier)" as NSString)
            }
            return badged
        case .application(let url):
            let key = "app:\(url.path)" as NSString
            let path = url.path
            let loaded = await Task.detached(priority: .utility) {
                rasterize(NSWorkspace.shared.icon(forFile: path), side: 64)
            }.value
            icons.setObject(loaded, forKey: key)
            return loaded
        case .symbol(let name):
            return symbolRowIcon(named: name, size: CGFloat(bucket))
        }
    }

    @State private var asyncIcon: NSImage?

    var body: some View {
        Group {
            switch source {
            case .type(let type) where type == .folder:
                Image(systemName: "folder.fill")
                    .font(.system(size: size * 0.86, weight: .regular))
                    .foregroundStyle(
                        LinearGradient(colors: [Color(rgb: 0xB7DDF6), Color(rgb: 0x5386B4)],
                                       startPoint: .top, endPoint: .bottom)
                    )
            case .type(let type):
                let key = "type:\(type.identifier)" as NSString
                let cached = Self.icons.object(forKey: key)
                let resolved = cached ?? asyncIcon ?? Self.genericFileIcon
                let style = FileAppearance.style(for: type)
                Image(nsImage: resolved).resizable().scaledToFit()
                    .overlay(alignment: .bottomTrailing) {
                        if let symbol = style.symbol, size >= 15 {
                            Image(systemName: symbol)
                                .font(.system(size: max(6, size * 0.23), weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: size * 0.45, height: size * 0.40)
                                .background(style.color, in: RoundedRectangle(cornerRadius: size * 0.08))
                        }
                    }
                    .modifier(AsyncIconLoaderModifier(active: cached == nil, id: type) {
                        if let hit = Self.icons.object(forKey: key) { return hit }
                        let styleRGB = FileAppearance.styleRGB(for: type)
                        let (loaded, row) = await Task.detached(priority: .userInitiated) {
                            let raw = NSWorkspace.shared.icon(for: type)
                            return (Self.rasterize(raw, side: 64),
                                    Self.rasterizeBadgedType(raw, rgb: styleRGB.rgb, symbol: styleRGB.symbol, side: 21))
                        }.value
                        Self.icons.setObject(loaded, forKey: key)
                        Self.icons.setObject(row, forKey: "rowtype:\(type.identifier)" as NSString)
                        return loaded
                    } onLoaded: { asyncIcon = $0 })
            case .application(let url):
                let key = "app:\(url.path)" as NSString
                let cached = Self.icons.object(forKey: key)
                let resolved = cached ?? asyncIcon ?? Self.genericAppIcon
                Image(nsImage: resolved).resizable().scaledToFit()
                    .modifier(AsyncIconLoaderModifier(active: cached == nil, id: url) {
                        if let hit = Self.icons.object(forKey: key) { return hit }
                        let path = url.path
                        let loaded = await Task.detached(priority: .utility) {
                            Self.rasterize(NSWorkspace.shared.icon(forFile: path), side: 64)
                        }.value
                        Self.icons.setObject(loaded, forKey: key)
                        return loaded
                    } onLoaded: { asyncIcon = $0 })
            case .symbol(let symbol):
                Image(systemName: symbol)
                    .font(.system(size: size * 0.66, weight: .medium))
                    .foregroundStyle(AtlasColor.gold)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

private struct AsyncIconLoaderModifier<ID: Equatable>: ViewModifier {
    let active: Bool
    let id: ID
    let load: @MainActor () async -> NSImage
    let onLoaded: @MainActor (NSImage) -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if active {
            content.task(id: id) {
                let image = await load()
                if !Task.isCancelled { onLoaded(image) }
            }
        } else {
            content
        }
    }
}

struct FileThumbnail: View {
    enum Style {
        case compact, inspector, preview

        var size: CGSize {
            switch self {
            case .compact: CGSize(width: 262, height: 84)
            case .inspector: CGSize(width: 258, height: 152)
            case .preview: CGSize(width: 380, height: 420)
            }
        }

        var iconSize: CGFloat {
            switch self {
            case .compact: 54
            case .inspector: 112
            case .preview: 240
            }
        }
    }

    let url: URL
    let identity: FileIdentity
    let icon: FileGlyph.Source
    var style: Style = .compact
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var thumbnail: NSImage?
    @State private var fileIcon: NSImage?

    var body: some View {
        ZStack {
            if style != .preview {
                RoundedRectangle(cornerRadius: 7)
                    .fill(.black.opacity(0.23))
                    .strokeBorder(AtlasColor.stroke)
            }
            if let thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: style == .preview ? 6 : 3))
                    .padding(style == .preview ? 0 : 6)
                    .transition(.opacity)
            } else if let fileIcon {
                Image(nsImage: fileIcon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: style.iconSize, height: style.iconSize)
            } else {
                FileGlyph(source: icon, size: style.iconSize)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: style.size.height)
        .accessibilityHidden(true)
        .task(id: identity) {
            thumbnail = nil
            fileIcon = nil
            let nativeIcon = await Task.detached(priority: .userInitiated) { [identity, url] () -> NSImage? in
                guard identity.matches(url) else { return nil }
                return NSWorkspace.shared.icon(forFile: url.path)
            }.value
            guard let nativeIcon, !Task.isCancelled else { return }
            fileIcon = nativeIcon
            let request = QLThumbnailGenerator.Request(
                fileAt: url, size: style.size, scale: displayScale, representationTypes: .thumbnail
            )
            let representation = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
            guard !Task.isCancelled, let representation, representation.type == .thumbnail else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) { thumbnail = representation.nsImage }
        }
    }
}
