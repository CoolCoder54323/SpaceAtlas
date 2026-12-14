import AppKit
import SwiftUI

struct SunburstView: View {
    typealias Sector = SunburstLayout.Sector

    let model: AtlasModel
    let layout: SunburstLayout?
    let totalLabel: String
    let waiting: Bool
    let selection: Sector.ID?
    let select: (Sector.ID?) -> Void
    let open: (Sector.ID, UnitPoint) -> Void

    var body: some View {
        SunburstStageRepresentable(
            layout: layout,
            totalLabel: totalLabel,
            waiting: waiting,
            selection: selection,
            transition: model.navigationTransition,
            select: select,
            open: open
        )
        .accessibilityIdentifier("sunburst")
    }

    static func branchColor(_ index: Int) -> Color {
        Color(nsColor: branchNSColor(index))
    }

    nonisolated static func branchNSColor(_ index: Int) -> NSColor {
        AtlasRankGradient.nsColor(AtlasRankGradient.forRank(index).stops[0], alpha: 1)
    }

    static let remainderColor = Color(rgb: 0x66737C)
    static let otherUsedColor = Color(rgb: 0x77708E)
    nonisolated private static let remainderGradient = AtlasRankGradient(
        stops: [0x4A555C, 0x363F45, 0x242B30], borderRGB: 0xFFFFFF, borderAlpha: 0.12)
    nonisolated private static let otherUsedGradient = AtlasRankGradient(
        stops: [0x5A5570, 0x403C52, 0x2A2736], borderRGB: 0xFFFFFF, borderAlpha: 0.14)

    nonisolated fileprivate static func gradient(for sector: Sector) -> AtlasRankGradient {
        guard let branch = sector.branch else {
            return sector.id == .otherUsed ? otherUsedGradient : remainderGradient
        }
        let base = AtlasRankGradient.forRank(branch)
        guard sector.depth > 0 else { return base }
        return AtlasRankGradient.sunburstChild(branchGradient: base, depth: sector.depth, siblingRank: sector.variant)
    }

    /// Fills `path` with a radial-direction gradient (inner highlight → outer shadow) at the sector's mid-angle.
    nonisolated fileprivate static func fillGradient(
        _ gradient: AtlasRankGradient, sector: Sector, path: CGPath,
        geometry: RingGeometry, alpha: CGFloat, in ctx: CGContext
    ) {
        let colors = gradient.stops.map { AtlasRankGradient.nsColor($0, alpha: alpha).cgColor } as CFArray
        let locations: [CGFloat] = gradient.stops.count == 3 ? [0, 0.5, 1] : (0..<gradient.stops.count).map {
            gradient.stops.count > 1 ? CGFloat($0) / CGFloat(gradient.stops.count - 1) : 0
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let cg = CGGradient(colorsSpace: space, colors: colors, locations: locations) else {
            ctx.addPath(path)
            ctx.setFillColor(AtlasRankGradient.nsColor(gradient.primaryRGB, alpha: alpha).cgColor)
            ctx.fillPath()
            return
        }
        let inner = geometry.innerRadius + CGFloat(sector.depth) * geometry.ringWidth + 1
        let outer = inner + max(0, geometry.ringWidth - 2)
        let mid = (sector.start + sector.end) * .pi - .pi / 2
        let dir = CGPoint(x: cos(mid), y: sin(mid))
        let start = CGPoint(x: geometry.center.x + dir.x * inner, y: geometry.center.y + dir.y * inner)
        let end = CGPoint(x: geometry.center.x + dir.x * outer, y: geometry.center.y + dir.y * outer)
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        ctx.drawLinearGradient(cg, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.restoreGState()
    }

    fileprivate struct RingGeometry: Equatable {
        let size: CGSize
        let center: CGPoint
        let innerRadius: CGFloat
        let ringWidth: CGFloat

        init(size: CGSize, rings: Int) {
            self.size = size
            self.center = CGPoint(x: size.width / 2, y: size.height / 2)
            let maximumRadius = max(1, min(size.width, size.height) / 2 - 16)
            self.innerRadius = maximumRadius * 0.31
            self.ringWidth = (maximumRadius - innerRadius) / max(1.35, Double(rings))
        }

        func sector(at point: CGPoint, in sectors: [Sector]) -> Sector? {
            let x = point.x - center.x
            let y = point.y - center.y
            let radial = (hypot(x, y) - innerRadius) / ringWidth
            guard radial >= 0, radial < Double(SunburstLayout.maximumRings) else { return nil }
            let bearing = atan2(y, x) / (.pi * 2) + 0.25
            let turn = bearing - floor(bearing)
            return sectors.first { $0.depth == Int(radial) && $0.start <= turn && turn < $0.end }
        }

        func anchor(for sector: Sector) -> UnitPoint {
            guard size.width > 0, size.height > 0 else { return .center }
            let midTurn = (sector.start + sector.end) * 0.5
            let angle = (midTurn * 360 - 90) * .pi / 180
            let radius = innerRadius + (CGFloat(sector.depth) + 0.5) * ringWidth
            let point = CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
            return UnitPoint(
                x: min(1, max(0, point.x / size.width)),
                y: min(1, max(0, point.y / size.height))
            )
        }

        func path(for sector: Sector) -> CGPath {
            let inner = innerRadius + CGFloat(sector.depth) * ringWidth + 1
            let outer = inner + max(0, ringWidth - 2)
            let gap = min((sector.end - sector.start) / 5, 0.5 / (2 * .pi * inner))
            let start = (sector.start + gap) * .pi * 2 - .pi / 2
            let end = (sector.end - gap) * .pi * 2 - .pi / 2
            let path = CGMutablePath()
            path.addArc(center: center, radius: outer, startAngle: start, endAngle: end, clockwise: false)
            path.addArc(center: center, radius: inner, startAngle: end, endAngle: start, clockwise: true)
            path.closeSubpath()
            return path
        }
    }
}

private struct SunburstStageRepresentable: NSViewRepresentable {
    let layout: SunburstLayout?
    let totalLabel: String
    let waiting: Bool
    let selection: SunburstLayout.Sector.ID?
    let transition: NavigationTransition
    let select: (SunburstLayout.Sector.ID?) -> Void
    let open: (SunburstLayout.Sector.ID, UnitPoint) -> Void

    func makeNSView(context: Context) -> SunburstStageView {
        SunburstStageView(
            layout: layout,
            totalLabel: totalLabel,
            waiting: waiting,
            selection: selection,
            transition: transition,
            select: select,
            open: open
        )
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SunburstStageView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    func updateNSView(_ view: SunburstStageView, context: Context) {
        view.apply(
            layout: layout,
            totalLabel: totalLabel,
            waiting: waiting,
            selection: selection,
            transition: transition,
            select: select,
            open: open
        )
    }
}

private struct SunburstContentKey: Equatable {
    let total: Int64
    let measured: Int64
    let otherUsed: Int64
    let sectorCount: Int
    let totalLabel: String
    let waiting: Bool
    let size: CGSize
}

@MainActor
private final class SunburstStageView: StageTransitionHost {
    private var layoutData: SunburstLayout?
    private var totalLabel: String
    private var waiting: Bool
    private var selection: SunburstLayout.Sector.ID?
    private var transition: NavigationTransition
    private var onSelect: (SunburstLayout.Sector.ID?) -> Void
    private var onOpen: (SunburstLayout.Sector.ID, UnitPoint) -> Void

    private var hoveredID: SunburstLayout.Sector.ID?
    private var lastContentKey: SunburstContentKey?
    private var space: SunburstView.RingGeometry?

    private var arcsLayer: SunburstArcsLayer?
    private var selectionLayer: SunburstHighlightLayer?
    private var emptyLayer: StageEmptyLayer?
    private let hoverLayer: SunburstHighlightLayer
    private let pillLayer: SunburstPillLayer

    init(
        layout: SunburstLayout?,
        totalLabel: String,
        waiting: Bool,
        selection: SunburstLayout.Sector.ID?,
        transition: NavigationTransition,
        select: @escaping (SunburstLayout.Sector.ID?) -> Void,
        open: @escaping (SunburstLayout.Sector.ID, UnitPoint) -> Void
    ) {
        self.layoutData = layout
        self.totalLabel = totalLabel
        self.waiting = waiting
        self.selection = selection
        self.transition = transition
        self.onSelect = select
        self.onOpen = open
        self.hoverLayer = SunburstHighlightLayer(scale: 2)
        self.pillLayer = SunburstPillLayer(scale: 2)
        super.init(frame: .zero)

        hoverLayer.zPosition = 10
        pillLayer.zPosition = 11
        layer?.addSublayer(hoverLayer)
        layer?.addSublayer(pillLayer)
    }

    override func stageBoundsDidChange() {
        render(forceRebuild: true)
    }

    override func stageBackingScaleDidChange() {
        updateContentContainerScale()
        arcsLayer?.contentsScale = backingScale
        arcsLayer?.setNeedsDisplay()
        selectionLayer?.contentsScale = backingScale
        selectionLayer?.setNeedsDisplay()
        emptyLayer?.contentsScale = backingScale
        emptyLayer?.setNeedsDisplay()
        hoverLayer.contentsScale = backingScale
        hoverLayer.setNeedsDisplay()
        pillLayer.contentsScale = backingScale
        pillLayer.setNeedsDisplay()
    }

    func apply(
        layout: SunburstLayout?,
        totalLabel: String,
        waiting: Bool,
        selection: SunburstLayout.Sector.ID?,
        transition: NavigationTransition,
        select: @escaping (SunburstLayout.Sector.ID?) -> Void,
        open: @escaping (SunburstLayout.Sector.ID, UnitPoint) -> Void
    ) {
        let generationChanged = self.transition.generation != transition.generation
        let selectionChanged = self.selection != selection
        self.layoutData = layout
        self.totalLabel = totalLabel
        self.waiting = waiting
        self.selection = selection
        self.transition = transition
        self.onSelect = select
        self.onOpen = open

        if generationChanged {
            hoveredID = nil
        }

        let nextKey = currentContentKey()
        if nextKey != lastContentKey || generationChanged {
            render(forceRebuild: false)
        } else if selectionChanged {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            updateSelectionHighlight()
            updateHoverAndPill()
            CATransaction.commit()
        }
    }

    private func currentContentKey() -> SunburstContentKey {
        SunburstContentKey(
            total: layoutData?.total ?? -1,
            measured: layoutData?.measured ?? -1,
            otherUsed: layoutData?.otherUsed ?? -1,
            sectorCount: layoutData?.sectors.count ?? 0,
            totalLabel: totalLabel,
            waiting: waiting,
            size: bounds.size
        )
    }

    private func render(forceRebuild: Bool) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        lastContentKey = currentContentKey()

        let sectors = layoutData?.sectors ?? []
        let rings = (sectors.map(\.depth).max() ?? 0) + 1
        let ringGeometry = SunburstView.RingGeometry(size: bounds.size, rings: rings)
        self.space = ringGeometry

        synchronizeScene(
            generation: transition.generation,
            direction: transition.direction,
            anchor: transition.anchor,
            hasContent: true,
            build: { [weak self] container in
                guard let self else { return }
                self.buildScene(in: container, geometry: ringGeometry)
            },
            updateInPlace: { [weak self] container in
                guard let self else { return }
                self.updateSceneInPlace(in: container, geometry: ringGeometry, forceRedraw: forceRebuild)
            }
        )
    }

    private func buildScene(in container: CALayer, geometry: SunburstView.RingGeometry) {
        arcsLayer = nil
        selectionLayer = nil
        emptyLayer = nil

        if let layoutData, !layoutData.sectors.isEmpty {
            let arcs = SunburstArcsLayer(layout: layoutData, geometry: geometry, totalLabel: totalLabel, scale: backingScale)
            arcs.frame = CGRect(origin: .zero, size: bounds.size)
            container.addSublayer(arcs)
            arcsLayer = arcs

            let sel = SunburstHighlightLayer(scale: backingScale)
            sel.frame = CGRect(origin: .zero, size: bounds.size)
            sel.zPosition = 5
            container.addSublayer(sel)
            selectionLayer = sel
            updateSelectionHighlight(in: sel, geometry: geometry)
        } else {
            let empty = StageEmptyLayer(
                symbolName: "chart.pie",
                title: waiting ? "Measuring items…" : "No sizes to chart",
                subtitle: nil,
                textColor: AtlasColor.secondaryNS,
                scale: backingScale
            )
            empty.frame = CGRect(origin: .zero, size: bounds.size)
            container.addSublayer(empty)
            emptyLayer = empty
        }
        updateHoverAndPill(geometry: geometry)
    }

    private func updateSceneInPlace(in container: CALayer, geometry: SunburstView.RingGeometry, forceRedraw: Bool) {
        if let layoutData, !layoutData.sectors.isEmpty {
            emptyLayer?.removeFromSuperlayer()
            emptyLayer = nil

            if let arcsLayer {
                arcsLayer.frame = CGRect(origin: .zero, size: bounds.size)
                arcsLayer.update(layout: layoutData, geometry: geometry, totalLabel: totalLabel, scale: backingScale, force: forceRedraw)
            } else {
                let arcs = SunburstArcsLayer(layout: layoutData, geometry: geometry, totalLabel: totalLabel, scale: backingScale)
                arcs.frame = CGRect(origin: .zero, size: bounds.size)
                container.addSublayer(arcs)
                arcsLayer = arcs
            }

            if let selectionLayer {
                selectionLayer.frame = CGRect(origin: .zero, size: bounds.size)
                updateSelectionHighlight(in: selectionLayer, geometry: geometry)
            } else {
                let sel = SunburstHighlightLayer(scale: backingScale)
                sel.frame = CGRect(origin: .zero, size: bounds.size)
                sel.zPosition = 5
                container.addSublayer(sel)
                selectionLayer = sel
                updateSelectionHighlight(in: sel, geometry: geometry)
            }
        } else {
            arcsLayer?.removeFromSuperlayer()
            arcsLayer = nil
            selectionLayer?.removeFromSuperlayer()
            selectionLayer = nil

            if let emptyLayer {
                emptyLayer.frame = CGRect(origin: .zero, size: bounds.size)
                emptyLayer.update(title: waiting ? "Measuring items…" : "No sizes to chart", subtitle: nil)
            } else {
                let empty = StageEmptyLayer(
                    symbolName: "chart.pie",
                    title: waiting ? "Measuring items…" : "No sizes to chart",
                    subtitle: nil,
                    textColor: AtlasColor.secondaryNS,
                    scale: backingScale
                )
                empty.frame = CGRect(origin: .zero, size: bounds.size)
                container.addSublayer(empty)
                emptyLayer = empty
            }
        }
        updateHoverAndPill(geometry: geometry)
    }

    private func updateSelectionHighlight(in targetLayer: SunburstHighlightLayer? = nil, geometry: SunburstView.RingGeometry? = nil) {
        let layer = targetLayer ?? selectionLayer
        guard let layer, let geometry = geometry ?? space, let layoutData, let selection,
              let sector = layoutData.sectors.first(where: { $0.id == selection }) else {
            layer?.configure(sector: nil, geometry: geometry ?? SunburstView.RingGeometry(size: bounds.size, rings: 1), lineWidth: 1.6, strokeAlpha: 0.95)
            return
        }
        layer.configure(sector: sector, geometry: geometry, lineWidth: 1.6, strokeAlpha: 0.95)
    }

    private func updateHoverAndPill(geometry: SunburstView.RingGeometry? = nil) {
        guard let geometry = geometry ?? space, let layoutData, !layoutData.sectors.isEmpty else {
            hoverLayer.isHidden = true
            pillLayer.isHidden = true
            return
        }
        hoverLayer.frame = CGRect(origin: .zero, size: bounds.size)
        let hoveredSector = hoveredID.flatMap { id in layoutData.sectors.first { $0.id == id } }
        let highlighted = (hoveredSector?.id != selection) ? hoveredSector : nil
        if let highlighted {
            hoverLayer.isHidden = false
            hoverLayer.configure(sector: highlighted, geometry: geometry, lineWidth: 1, strokeAlpha: 0.62)
        } else {
            hoverLayer.isHidden = true
        }

        let activeSector = hoveredSector ?? selection.flatMap { id in layoutData.sectors.first { $0.id == id } }
        if let activeSector {
            let text = "\(activeSector.name)  ·  \(formatBytes(activeSector.bytes))"
            pillLayer.configure(text: text, containerSize: bounds.size, scale: backingScale)
            pillLayer.isHidden = false
        } else {
            pillLayer.isHidden = true
        }
    }

    // MARK: - Pointer Interaction

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseExited(with event: NSEvent) {
        guard hoveredID != nil else { return }
        hoveredID = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateHoverAndPill()
        CATransaction.commit()
    }

    override func mouseMoved(with event: NSEvent) {
        guard let space, let layoutData, !layoutData.sectors.isEmpty else { return }
        let point = convert(event.locationInWindow, from: nil)
        let hit = space.sector(at: point, in: layoutData.sectors)?.id
        guard hit != hoveredID else { return }
        hoveredID = hit
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateHoverAndPill()
        CATransaction.commit()
    }

    override func mouseDown(with event: NSEvent) {
        guard let space, let layoutData, !layoutData.sectors.isEmpty else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard let sector = space.sector(at: point, in: layoutData.sectors) else {
            if event.clickCount == 1 { onSelect(nil) }
            return
        }
        if event.clickCount >= 2 {
            let anchor = space.anchor(for: sector)
            hoveredID = nil
            onOpen(sector.id, anchor)
        } else {
            onSelect(sector.id)
        }
    }
}

// MARK: - CoreAnimation Sunburst Layers

private final class SunburstArcsLayer: SilentLayer {
    private var layoutData: SunburstLayout
    private var geometry: SunburstView.RingGeometry
    private var totalLabel: String

    init(layout: SunburstLayout, geometry: SunburstView.RingGeometry, totalLabel: String, scale: CGFloat) {
        self.layoutData = layout
        self.geometry = geometry
        self.totalLabel = totalLabel
        super.init()
        contentsScale = scale
        isOpaque = false
        setNeedsDisplay()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func update(layout: SunburstLayout, geometry: SunburstView.RingGeometry, totalLabel: String, scale: CGFloat, force: Bool) {
        contentsScale = scale
        let changed = force
            || self.layoutData.total != layout.total
            || self.layoutData.measured != layout.measured
            || self.layoutData.otherUsed != layout.otherUsed
            || self.layoutData.sectors.count != layout.sectors.count
            || self.geometry != geometry
            || self.totalLabel != totalLabel
        self.layoutData = layout
        self.geometry = geometry
        self.totalLabel = totalLabel
        if changed { setNeedsDisplay() }
    }

    override func draw(in ctx: CGContext) {
        AtlasItemMenuHandler.drawFlipped(in: self, ctx: ctx) { ctx in
            for sector in layoutData.sectors {
                let path = geometry.path(for: sector)
                SunburstView.fillGradient(SunburstView.gradient(for: sector), sector: sector, path: path,
                                          geometry: geometry, alpha: 0.86, in: ctx)
            }

            let maxWidth = max(1, geometry.innerRadius * 1.85)
            let baseFontSize = min(32, max(10, geometry.innerRadius * 0.47))
            let totalString = formatBytes(layoutData.total)
            let font = Self.monospacedSerifFont(fitting: totalString, maxWidth: maxWidth, startingSize: baseFontSize)
            let para = NSMutableParagraphStyle()
            para.alignment = .center
            para.lineBreakMode = .byTruncatingTail

            let totalAttr = NSAttributedString(
                string: totalString,
                attributes: [.font: font, .foregroundColor: AtlasColor.ivoryNS, .paragraphStyle: para]
            )
            let subAttr = NSAttributedString(
                string: totalLabel,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 10, weight: .medium),
                    .foregroundColor: AtlasColor.secondaryNS,
                    .paragraphStyle: para,
                ]
            )

            let totalSz = totalAttr.size()
            let subSz = subAttr.size()
            let blockH = totalSz.height + 4 + subSz.height
            let topY = geometry.center.y - blockH * 0.5
            totalAttr.draw(in: NSRect(x: geometry.center.x - maxWidth * 0.5, y: topY, width: maxWidth, height: totalSz.height))
            subAttr.draw(in: NSRect(x: geometry.center.x - maxWidth * 0.5, y: topY + totalSz.height + 4, width: maxWidth, height: subSz.height))
        }
    }

    private static func monospacedSerifFont(fitting string: String, maxWidth: CGFloat, startingSize: CGFloat) -> NSFont {
        var size = startingSize
        let minSize = startingSize * 0.5
        while size > minSize {
            let font = serifFont(size: size)
            let w = (string as NSString).size(withAttributes: [.font: font]).width
            if w <= maxWidth { return font }
            size = max(minSize, size - 1.5)
        }
        return serifFont(size: minSize)
    }

    private static func serifFont(size: CGFloat) -> NSFont {
        let baseDesc = NSFont.systemFont(ofSize: size, weight: .regular).fontDescriptor
        let serifDesc = (baseDesc.withDesign(.serif) ?? baseDesc).addingAttributes([
            .featureSettings: [[
                NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
                .selectorIdentifier: kMonospacedNumbersSelector,
            ]],
        ])
        return NSFont(descriptor: serifDesc, size: size) ?? NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)
    }
}

private final class SunburstHighlightLayer: SilentLayer {
    private var sector: SunburstLayout.Sector?
    private var geometry: SunburstView.RingGeometry?
    private var strokeWidth: CGFloat = 1
    private var strokeAlpha: CGFloat = 0.62

    init(scale: CGFloat) {
        super.init()
        contentsScale = scale
        isOpaque = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func configure(sector: SunburstLayout.Sector?, geometry: SunburstView.RingGeometry, lineWidth: CGFloat, strokeAlpha: CGFloat) {
        let changed = self.sector?.id != sector?.id
            || self.geometry != geometry
            || self.strokeWidth != lineWidth
            || self.strokeAlpha != strokeAlpha
        self.sector = sector
        self.geometry = geometry
        self.strokeWidth = lineWidth
        self.strokeAlpha = strokeAlpha
        if changed { setNeedsDisplay() }
    }

    override func draw(in ctx: CGContext) {
        guard let sector, let geometry else { return }
        AtlasItemMenuHandler.drawFlipped(in: self, ctx: ctx) { ctx in
            let path = geometry.path(for: sector)
            let gradient = SunburstView.gradient(for: sector)
            SunburstView.fillGradient(gradient, sector: sector, path: path, geometry: geometry, alpha: 1, in: ctx)

            // Soft border glow in the gradient's accent, then a crisp ivory edge.
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: 6, color: gradient.borderCGColor)
            ctx.addPath(path)
            ctx.setStrokeColor(gradient.borderCGColor)
            ctx.setLineWidth(strokeWidth + 1.4)
            ctx.strokePath()
            ctx.restoreGState()

            ctx.addPath(path)
            ctx.setStrokeColor(AtlasColor.ivoryNS.withAlphaComponent(strokeAlpha).cgColor)
            ctx.setLineWidth(strokeWidth)
            ctx.strokePath()
        }
    }
}

private final class SunburstPillLayer: SilentLayer {
    private var currentText = ""
    private var attrString: NSAttributedString?

    init(scale: CGFloat) {
        super.init()
        contentsScale = scale
        isOpaque = false
        backgroundColor = AtlasColor.canvasNS.cgColor
        borderWidth = 1
        borderColor = NSColor.white.withAlphaComponent(0.12).cgColor
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func configure(text: String, containerSize: CGSize, scale: CGFloat) {
        contentsScale = scale
        if currentText != text || attrString == nil {
            currentText = text
            let para = NSMutableParagraphStyle()
            para.lineBreakMode = .byTruncatingMiddle
            para.alignment = .center
            attrString = NSAttributedString(
                string: text,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 11, weight: .medium),
                    .foregroundColor: AtlasColor.ivoryNS,
                    .paragraphStyle: para,
                ]
            )
            setNeedsDisplay()
        }
        guard let attrString else { return }
        let textSz = attrString.size()
        let maxW = max(40, containerSize.width - 28)
        let pillW = min(maxW, ceil(textSz.width) + 20)
        let pillH = ceil(textSz.height) + 10
        cornerRadius = pillH * 0.5
        frame = CGRect(
            x: (containerSize.width - pillW) * 0.5,
            y: max(7, containerSize.height - 7 - pillH),
            width: pillW,
            height: pillH
        )
    }

    override func draw(in ctx: CGContext) {
        guard let attrString else { return }
        AtlasItemMenuHandler.drawFlipped(in: self, ctx: ctx) { _ in
            let rect = NSRect(x: 10, y: 5, width: max(0, bounds.width - 20), height: max(0, bounds.height - 10))
            attrString.draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }
}
