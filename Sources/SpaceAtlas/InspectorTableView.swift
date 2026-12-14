import AppKit
import AtlasCore
import os
import SwiftUI

struct InspectorTableView: NSViewRepresentable {
    let model: AtlasModel
    let result: ScanResult
    let rows: [Int]
    let scope: URL
    let selection: Int?
    let layout: SunburstLayout?
    let onSelect: (Int) -> Void
    let onOpen: (Int) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model, onSelect: onSelect, onOpen: onOpen)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: InspectorScrollView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    func makeNSView(context: Context) -> InspectorScrollView {
        let scroll = InspectorScrollView()
        context.coordinator.attach(to: scroll)
        context.coordinator.update(result: result, rows: rows, scope: scope, selection: selection, layout: layout)
        return scroll
    }

    func updateNSView(_ scroll: InspectorScrollView, context: Context) {
        context.coordinator.model = model
        context.coordinator.onSelect = onSelect
        context.coordinator.onOpen = onOpen
        context.coordinator.update(result: result, rows: rows, scope: scope, selection: selection, layout: layout)
    }

    @MainActor
    final class Coordinator: NSObject {
        var model: AtlasModel
        var onSelect: (Int) -> Void
        var onOpen: (Int) -> Void
        weak var scrollView: InspectorScrollView?
        nonisolated(unsafe) private var boundsObserver: NSObjectProtocol?

        private var result: ScanResult?
        private var rows: [Int] = []
        private var scope: URL?
        private var selection: Int?
        private var layout: SunburstLayout?
        private var metric: SizeMetric = .disk
        private var scanning = false
        private var showingListing = false
        private var collected = Set<URL>()
        private let menuHandler = AtlasItemMenuHandler()

        init(model: AtlasModel, onSelect: @escaping (Int) -> Void, onOpen: @escaping (Int) -> Void) {
            self.model = model
            self.onSelect = onSelect
            self.onOpen = onOpen
        }

        deinit {
            if let boundsObserver {
                NotificationCenter.default.removeObserver(boundsObserver)
            }
        }

        func attach(to scroll: InspectorScrollView) {
            self.scrollView = scroll
            let doc = scroll.documentListView
            doc.onHoverRowChanged = { [weak doc] row in
                doc?.updateHover(row)
            }
            doc.onSelectRow = { [weak self] row in
                guard let self, self.rows.indices.contains(row) else { return }
                let index = self.rows[row]
                if self.selection != index {
                    self.selection = index
                    doc.updateSelection(row: row)
                }
                self.onSelect(index)
            }
            doc.onOpenRow = { [weak self] row in
                guard let self, self.rows.indices.contains(row) else { return }
                self.onOpen(self.rows[row])
            }
            doc.onMenuForRow = { [weak self] row in
                guard let self, self.rows.indices.contains(row) else { return nil }
                let menu = NSMenu()
                self.menuHandler.populate(menu, model: self.model, index: self.rows[row])
                return menu.items.isEmpty ? nil : menu
            }

            scroll.contentView.postsBoundsChangedNotifications = true
            boundsObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scroll.contentView,
                queue: .main
            ) { [weak doc] _ in
                MainActor.assumeIsolated {
                    doc?.layoutVisibleRows(forceReconfigure: false)
                }
            }
        }

        func update(result: ScanResult, rows: [Int], scope: URL, selection: Int?, layout: SunburstLayout?) {
            let scopeChanged = self.scope != scope
            let collected = Set(model.collection.map(\.id))
            let dataChanged = scopeChanged
                || self.collected != collected
                || self.rows != rows
                || self.result?.rootURL != result.rootURL
                || self.result?.nodes[0].allocated != result.nodes[0].allocated
                || self.result?.nodes[0].logical != result.nodes[0].logical
                || self.result?.nodes.count != result.nodes.count
                || self.metric != model.metric
                || self.scanning != model.scanning
                || self.showingListing != model.showingListing
                || (self.layout == nil) != (layout == nil)
                || self.layout?.branches.count != layout?.branches.count
            let selectionChanged = self.selection != selection

            self.result = result
            self.rows = rows
            self.scope = scope
            self.selection = selection
            self.layout = layout
            self.metric = model.metric
            self.scanning = model.scanning
            self.showingListing = model.showingListing
            self.collected = collected

            guard let scroll = scrollView else { return }
            let doc = scroll.documentListView
            let selectedRow = selection.flatMap { rows.firstIndex(of: $0) }

            if dataChanged {
                doc.setData(
                    result: result,
                    rows: rows,
                    layout: layout,
                    metric: metric,
                    scanning: scanning,
                    showingListing: showingListing,
                    collected: collected,
                    selectedRow: selectedRow,
                    viewportWidth: scroll.contentSize.width
                )
                if scopeChanged {
                    if abs(scroll.contentView.bounds.origin.y) > 0.5 {
                        scroll.contentView.scroll(to: .zero)
                        scroll.reflectScrolledClipView(scroll.contentView)
                    }
                    doc.updateHover(nil)
                }
                doc.layoutVisibleRows(forceReconfigure: true)
            } else if selectionChanged {
                doc.updateSelection(row: selectedRow)
                if let selectedRow {
                    doc.scrollRowToVisible(selectedRow)
                }
            }
        }
    }
}

final class InspectorScrollView: NSScrollView {
    let documentListView = InspectorDocumentView()

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 286, height: 400))
        drawsBackground = false
        hasVerticalScroller = true
        hasHorizontalScroller = false
        autohidesScrollers = true
        borderType = .noBorder
        automaticallyAdjustsContentInsets = false
        documentView = documentListView
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func layout() {
        super.layout()
        documentListView.syncWidth(contentSize.width)
    }
}

@MainActor
final class InspectorDocumentView: NSView {
    static let rowHeight: CGFloat = 38
    static let rowSpacing: CGFloat = 1
    static let stride: CGFloat = rowHeight + rowSpacing
    static let verticalPad: CGFloat = 7

    var onHoverRowChanged: ((Int?) -> Void)?
    var onSelectRow: ((Int) -> Void)?
    var onOpenRow: ((Int) -> Void)?
    var onMenuForRow: ((Int) -> NSMenu?)?

    private var result: ScanResult?
    private var rows: [Int] = []
    private var layout: SunburstLayout?
    private var metric: SizeMetric = .disk
    private var scanning = false
    private var showingListing = false
    private var collected = Set<URL>()
    private var selectedRow: Int?
    private var hoveredRow: Int?
    private var lastWidth: CGFloat = 286
    private var backingScale: CGFloat = 2
    private var tracking: NSTrackingArea?

    private var activeLayers: [Int: InspectorRowLayer] = [:]
    private var recycledLayers: [InspectorRowLayer] = []
    private var cachedAccessibility: [NSAccessibilityElement]?

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let root = CALayer()
        root.isGeometryFlipped = true
        self.layer = root
        self.wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshBackingScale()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        refreshBackingScale()
    }

    private func refreshBackingScale() {
        let next = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        if abs(next - backingScale) > 0.01 {
            backingScale = next
            for layer in activeLayers.values {
                layer.updateScale(next)
            }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    func setData(
        result: ScanResult,
        rows: [Int],
        layout: SunburstLayout?,
        metric: SizeMetric,
        scanning: Bool,
        showingListing: Bool,
        collected: Set<URL>,
        selectedRow: Int?,
        viewportWidth: CGFloat
    ) {
        self.result = result
        self.rows = rows
        self.layout = layout
        self.metric = metric
        self.scanning = scanning
        self.showingListing = showingListing
        self.collected = collected
        self.selectedRow = selectedRow
        self.cachedAccessibility = nil

        let totalHeight = Self.verticalPad * 2 + (rows.isEmpty ? 0 : CGFloat(rows.count) * Self.stride - Self.rowSpacing)
        let targetWidth = max(1, viewportWidth > 0 ? viewportWidth : lastWidth)
        lastWidth = targetWidth
        frame = NSRect(x: 0, y: 0, width: targetWidth, height: totalHeight)
    }

    func syncWidth(_ width: CGFloat) {
        let target = max(1, width)
        guard abs(target - lastWidth) > 0.5 else {
            layoutVisibleRows(forceReconfigure: false)
            return
        }
        lastWidth = target
        frame.size.width = target
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (row, layer) in activeLayers {
            layer.setRowFrame(rowFrame(for: row))
        }
        CATransaction.commit()
        layoutVisibleRows(forceReconfigure: false)
    }

    func updateSelection(row: Int?) {
        let prev = selectedRow
        selectedRow = row
        guard prev != row else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let prev, let layer = activeLayers[prev] {
            layer.setHighlight(selected: false, hovered: hoveredRow == prev)
        }
        if let row, let layer = activeLayers[row] {
            layer.setHighlight(selected: true, hovered: hoveredRow == row)
        }
        CATransaction.commit()
    }

    func updateHover(_ row: Int?) {
        let clamped = (row.map { rows.indices.contains($0) ? $0 : nil }) ?? nil
        guard clamped != hoveredRow else { return }
        let prev = hoveredRow
        hoveredRow = clamped
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let prev, let layer = activeLayers[prev] {
            layer.setHighlight(selected: selectedRow == prev, hovered: false)
        }
        if let clamped, let layer = activeLayers[clamped] {
            layer.setHighlight(selected: selectedRow == clamped, hovered: true)
        }
        CATransaction.commit()
    }

    func scrollRowToVisible(_ row: Int) {
        guard rows.indices.contains(row) else { return }
        scrollToVisible(rowFrame(for: row))
    }

    func layoutVisibleRows(forceReconfigure: Bool) {
        guard let result, !rows.isEmpty, let root = layer else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            recycleAll()
            CATransaction.commit()
            return
        }

        let vis = visibleRect
        let first = max(0, Int(floor((vis.minY - Self.verticalPad) / Self.stride)) - 1)
        let last = min(rows.count - 1, Int(ceil((vis.maxY - Self.verticalPad) / Self.stride)) + 1)
        let range = first <= last ? (first ..< (last + 1)) : (0 ..< 0)

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let keys = Array(activeLayers.keys)
        for row in keys where !range.contains(row) {
            if let removed = activeLayers.removeValue(forKey: row) {
                removed.prepareForReuse()
                removed.removeFromSuperlayer()
                recycledLayers.append(removed)
            }
        }

        for row in range {
            let existing = activeLayers[row]
            let needsConfigure = existing == nil || forceReconfigure
            let layer: InspectorRowLayer
            if let existing {
                layer = existing
            } else if let reused = recycledLayers.popLast() {
                layer = reused
                activeLayers[row] = layer
                root.addSublayer(layer)
                layer.updateScale(backingScale)
            } else {
                layer = InspectorRowLayer(scale: backingScale)
                activeLayers[row] = layer
                root.addSublayer(layer)
            }

            let targetFrame = rowFrame(for: row)
            let resized = layer.bounds.size != targetFrame.size
            layer.setRowFrame(targetFrame)

            if needsConfigure {
                let index = rows[row]
                let item = result.nodes[index]
                let url = result.url(for: index)
                let measured = metric.value(item)
                let waiting = item.kind == .directory && (showingListing || (scanning && measured == 0))
                let sizeText = waiting ? "Awaiting size" : formatBytes(measured)

                let total = metric.value(result.nodes[0])
                let share = showingListing || waiting || total <= 0 ? 0 : min(1, Double(measured) / Double(total))
                let animateShare = scanning && existing != nil && !resized && vis.intersects(targetFrame)
                    && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                let dotNSColor = layout.flatMap { layout in
                    layout.branches[index].map(SunburstView.branchNSColor)
                        ?? (measured > 0 ? NSColor(SunburstView.remainderColor) : nil)
                }
                layer.setShare(share, color: dotNSColor?.cgColor ?? AtlasColor.goldNS.cgColor,
                               itemURL: url, animate: animateShare)
                if layout != nil {
                    layer.configureDot(
                        name: item.name,
                        sizeText: sizeText,
                        isDirectory: item.kind == .directory,
                        dotColor: dotNSColor,
                        selected: selectedRow == row,
                        hovered: hoveredRow == row
                    )
                } else {
                    let source = collected.contains(url) ? FileGlyph.Source.symbol("tray.full.fill")
                        : FileAppearance(item, url: url).icon
                    layer.configureIcon(
                        name: item.name,
                        sizeText: sizeText,
                        isDirectory: item.kind == .directory,
                        glyphSource: source,
                        selected: selectedRow == row,
                        hovered: hoveredRow == row
                    )
                }
            }
        }

        CATransaction.commit()
    }

    private func recycleAll() {
        for layer in activeLayers.values {
            layer.prepareForReuse()
            layer.removeFromSuperlayer()
            recycledLayers.append(layer)
        }
        activeLayers.removeAll(keepingCapacity: true)
    }

    private func rowFrame(for row: Int) -> CGRect {
        CGRect(x: 0, y: Self.verticalPad + CGFloat(row) * Self.stride, width: lastWidth, height: Self.rowHeight)
    }

    private func rowIndex(at point: NSPoint) -> Int? {
        let localY = point.y - Self.verticalPad
        guard localY >= 0 else { return nil }
        let idx = Int(localY / Self.stride)
        guard rows.indices.contains(idx) else { return nil }
        let inRowY = localY - CGFloat(idx) * Self.stride
        return inRowY <= Self.rowHeight ? idx : nil
    }

    // MARK: - Pointer & Menu Interaction

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        onHoverRowChanged?(rowIndex(at: point))
    }

    override func mouseExited(with event: NSEvent) {
        onHoverRowChanged?(nil)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let row = rowIndex(at: point) else { return }
        if event.clickCount >= 2 {
            onOpenRow?(row)
        } else {
            onSelectRow?(row)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        guard let row = rowIndex(at: point) else { return nil }
        return onMenuForRow?(row)
    }

    // MARK: - Accessibility

    override func isAccessibilityElement() -> Bool { false }

    override func accessibilityChildren() -> [Any]? {
        if let cachedAccessibility { return cachedAccessibility }
        guard let result else { return [] }
        var elements: [NSAccessibilityElement] = []
        elements.reserveCapacity(rows.count)
        for (row, index) in rows.enumerated() {
            let item = result.nodes[index]
            let measured = metric.value(item)
            let waiting = item.kind == .directory && (showingListing || (scanning && measured == 0))
            let sizeText = waiting ? "Awaiting size" : formatBytes(measured)
            let elem = NSAccessibilityElement()
            elem.setAccessibilityParent(self)
            elem.setAccessibilityRole(.row)
            elem.setAccessibilityLabel(item.name)
            let staged = !collected.isEmpty && collected.contains(result.url(for: index))
            elem.setAccessibilityValue(staged ? "\(sizeText), in Collection" : sizeText)
            elem.setAccessibilityIdentifier("item-\(index)")
            let rect = rowFrame(for: row)
            let screenRect = window.map { $0.convertToScreen(convert(rect, to: nil)) } ?? rect
            elem.setAccessibilityFrame(screenRect)
            elements.append(elem)
        }
        cachedAccessibility = elements
        return elements
    }
}

@MainActor
private final class InspectorRowLayer: SilentLayer {
    private struct SendableAttr: @unchecked Sendable {
        let attr: NSAttributedString
    }

    private struct SendableColor: @unchecked Sendable {
        let cgColor: CGColor
    }

    private struct RowSpec: Sendable {
        var configured: Bool = false
        var name: String = ""
        var sizeText: String = ""
        var isDirectory: Bool = false
        var dotColor: SendableColor?
        var isDotMode: Bool = false
        var iconCG: CGImage?
        var selected: Bool = false
        var hovered: Bool = false
        var nameAttr: SendableAttr?
        var sizeAttr: SendableAttr?
        var sizeWidth: CGFloat = 0
    }

    private struct RowMetrics: @unchecked Sendable {
        let nameFont: NSFont
        let sizeFont: NSFont
        let nameLineHeight: CGFloat
        let sizeLineHeight: CGFloat
        let chevronImage: NSImage?
        let selectedPillColor: CGColor
        let hoveredPillColor: CGColor

        static let shared = RowMetrics()

        private init() {
            let nf = NSFont.systemFont(ofSize: 12)
            let sf = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
            self.nameFont = nf
            self.sizeFont = sf
            self.nameLineHeight = ceil(nf.ascender - nf.descender + max(1, nf.leading))
            self.sizeLineHeight = ceil(sf.ascender - sf.descender + max(1, sf.leading))
            self.chevronImage = AtlasItemMenuHandler.tintedSymbolImage(
                named: "chevron.right", pointSize: 8, weight: .semibold, color: AtlasColor.secondaryNS
            )
            self.selectedPillColor = NSColor(srgbRed: 0xF1 / 255.0, green: 0xCA / 255.0, blue: 0x78 / 255.0, alpha: 0.16).cgColor
            self.hoveredPillColor = NSColor.white.withAlphaComponent(0.09).cgColor
        }
    }

    private let specLock = OSAllocatedUnfairLock(initialState: RowSpec())
    private var iconTask: Task<Void, Never>?
    private var currentSource: FileGlyph.Source?
    private var cachedName = ""
    private var cachedSizeText = ""
    private var cachedNameAttr: SendableAttr?
    private var cachedSizeAttr: SendableAttr?
    private var cachedSizeWidth: CGFloat = 0
    private let shareTrack = SilentLayer()
    private let shareFill = SilentLayer()
    private var share: Double = 0
    private var shareItemURL: URL?
    private static let shareWidthAnimationKey = "shareWidth"
    nonisolated private static let nameX: CGFloat = 44
    nonisolated private static let chevronWidth: CGFloat = 7
    nonisolated private static let trailingInset: CGFloat = 15
    nonisolated private static let sizeTrailingGap: CGFloat = 4

    init(scale: CGFloat) {
        super.init()
        contentsScale = scale
        isOpaque = false
        shareTrack.backgroundColor = CGColor(gray: 1, alpha: 0.08)
        shareTrack.isHidden = true
        shareFill.isHidden = true
        shareFill.anchorPoint = .zero
        addSublayer(shareTrack)
        addSublayer(shareFill)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func cancelIconLoad() {
        iconTask?.cancel()
        iconTask = nil
        currentSource = nil
    }

    func prepareForReuse() {
        cancelIconLoad()
        shareItemURL = nil
        share = 0
        updateShareGeometry(animate: false)
    }

    func updateScale(_ scale: CGFloat) {
        guard abs(contentsScale - scale) > 0.01 else { return }
        contentsScale = scale
        updateShareGeometry(animate: false)
        setNeedsDisplay()
    }

    func setRowFrame(_ target: CGRect) {
        guard frame != target else { return }
        let resized = bounds.size != target.size
        frame = target
        if resized {
            updateShareGeometry(animate: false)
            setNeedsDisplay()
        }
    }

    func setShare(_ share: Double, color: CGColor, itemURL: URL, animate: Bool) {
        let sameItem = shareItemURL == itemURL
        shareItemURL = itemURL
        self.share = share
        if shareFill.backgroundColor != color { shareFill.backgroundColor = color }
        updateShareGeometry(animate: animate && sameItem)
    }

    private func updateShareGeometry(animate: Bool) {
        let hidden = share <= 0
        let canAnimate = animate && !hidden && !shareFill.isHidden
        if !canAnimate { shareFill.removeAnimation(forKey: Self.shareWidthAnimationKey) }
        shareTrack.isHidden = hidden
        shareFill.isHidden = hidden
        let trackWidth = max(0, bounds.width - Self.trailingInset - Self.chevronWidth - Self.sizeTrailingGap - Self.nameX)
        // Match the flipped drawing coordinates used for the row text.
        let trackHeight: CGFloat = 2
        let bottomInset: CGFloat = 4
        let trackY = contentsAreFlipped() ? bounds.height - bottomInset - trackHeight : bottomInset
        let trackFrame = CGRect(x: Self.nameX, y: trackY, width: trackWidth, height: trackHeight)
        shareTrack.frame = trackFrame
        shareFill.position = trackFrame.origin

        let scale = contentsScale
        let width = hidden ? 0 : max(1, (trackWidth * share * scale).rounded() / scale)
        let targetBounds = CGRect(x: 0, y: 0, width: width, height: trackFrame.height)
        guard shareFill.bounds != targetBounds else { return }
        let fromWidth = canAnimate ? shareFill.presentation()?.bounds.width ?? shareFill.bounds.width : width
        shareFill.bounds = targetBounds
        guard canAnimate && fromWidth != width else {
            shareFill.removeAnimation(forKey: Self.shareWidthAnimationKey)
            return
        }

        let animation = CABasicAnimation(keyPath: "bounds.size.width")
        animation.fromValue = fromWidth
        animation.toValue = width
        animation.duration = 0.16
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        shareFill.add(animation, forKey: Self.shareWidthAnimationKey)
    }

    func setHighlight(selected: Bool, hovered: Bool) {
        let changed = specLock.withLock { s -> Bool in
            if s.selected == selected && s.hovered == hovered { return false }
            s.selected = selected
            s.hovered = hovered
            return true
        }
        if changed { setNeedsDisplay() }
    }

    func configureDot(
        name: String,
        sizeText: String,
        isDirectory: Bool,
        dotColor: NSColor?,
        selected: Bool,
        hovered: Bool
    ) {
        cancelIconLoad()
        prepareStrings(name: name, sizeText: sizeText)
        let dotSendable = dotColor.map { SendableColor(cgColor: $0.cgColor) }
        applySpec(
            name: name,
            sizeText: sizeText,
            isDirectory: isDirectory,
            isDotMode: true,
            dotColor: dotSendable,
            iconCG: nil,
            selected: selected,
            hovered: hovered
        )
    }

    func configureIcon(
        name: String,
        sizeText: String,
        isDirectory: Bool,
        glyphSource: FileGlyph.Source,
        selected: Bool,
        hovered: Bool
    ) {
        prepareStrings(name: name, sizeText: sizeText)

        let initialCG: CGImage?
        if currentSource == glyphSource {
            initialCG = specLock.withLock { $0.iconCG }
        } else {
            cancelIconLoad()
            currentSource = glyphSource
            if let cachedCG = FileGlyph.cachedGlyphCGImage(for: glyphSource, side: 21) {
                initialCG = cachedCG
            } else {
                initialCG = FileGlyph.fallbackCGImage(for: glyphSource)
                iconTask = Task { @MainActor [weak self] in
                    let loaded = await FileGlyph.loadGlyphCGImage(for: glyphSource, side: 21)
                    guard !Task.isCancelled, let self, self.currentSource == glyphSource, let loaded else { return }
                    self.specLock.withLock { $0.iconCG = loaded }
                    self.setNeedsDisplay()
                }
            }
        }

        applySpec(
            name: name,
            sizeText: sizeText,
            isDirectory: isDirectory,
            isDotMode: false,
            dotColor: nil,
            iconCG: initialCG,
            selected: selected,
            hovered: hovered
        )
    }

    private func applySpec(
        name: String,
        sizeText: String,
        isDirectory: Bool,
        isDotMode: Bool,
        dotColor: SendableColor?,
        iconCG: CGImage?,
        selected: Bool,
        hovered: Bool
    ) {
        let nAttr = cachedNameAttr
        let sAttr = cachedSizeAttr
        let sWidth = cachedSizeWidth
        let changed = specLock.withLock { s -> Bool in
            let same = s.configured
                && s.isDotMode == isDotMode
                && s.name == name
                && s.sizeText == sizeText
                && s.isDirectory == isDirectory
                && s.dotColor?.cgColor == dotColor?.cgColor
                && s.iconCG === iconCG
                && s.selected == selected
                && s.hovered == hovered
            if same { return false }
            s.configured = true
            s.name = name
            s.sizeText = sizeText
            s.isDirectory = isDirectory
            s.dotColor = dotColor
            s.isDotMode = isDotMode
            s.iconCG = iconCG
            s.selected = selected
            s.hovered = hovered
            s.nameAttr = nAttr
            s.sizeAttr = sAttr
            s.sizeWidth = sWidth
            return true
        }
        if changed { setNeedsDisplay() }
    }

    private func prepareStrings(name: String, sizeText: String) {
        let metrics = RowMetrics.shared
        if cachedName != name || cachedNameAttr == nil {
            cachedName = name
            let para = NSMutableParagraphStyle()
            para.lineBreakMode = .byTruncatingMiddle
            cachedNameAttr = SendableAttr(attr: NSAttributedString(
                string: name,
                attributes: [.font: metrics.nameFont, .foregroundColor: AtlasColor.ivoryNS, .paragraphStyle: para]
            ))
        }
        if cachedSizeText != sizeText || cachedSizeAttr == nil {
            cachedSizeText = sizeText
            let para = NSMutableParagraphStyle()
            para.alignment = .right
            let attr = NSAttributedString(
                string: sizeText,
                attributes: [.font: metrics.sizeFont, .foregroundColor: AtlasColor.secondaryNS, .paragraphStyle: para]
            )
            cachedSizeAttr = SendableAttr(attr: attr)
            cachedSizeWidth = ceil(attr.size().width)
        }
    }

    override func draw(in ctx: CGContext) {
        let spec = specLock.withLock { $0 }
        let metrics = RowMetrics.shared
        let w = bounds.width
        let h = bounds.height
        guard w > 0, h > 0 else { return }

        AtlasItemMenuHandler.drawFlipped(in: self, ctx: ctx) { ctx in
            if spec.selected || spec.hovered {
                let pillRect = bounds.insetBy(dx: 7, dy: 0)
                if pillRect.width > 0, pillRect.height > 0 {
                    let pillPath = CGPath(roundedRect: pillRect, cornerWidth: 6, cornerHeight: 6, transform: nil)
                    ctx.addPath(pillPath)
                    ctx.setFillColor(spec.selected ? metrics.selectedPillColor : metrics.hoveredPillColor)
                    ctx.fillPath()
                }
            }

            if spec.isDotMode {
                if let dotColor = spec.dotColor {
                    let dotRect = CGRect(x: 19.5, y: (h - 8) * 0.5, width: 8, height: 8)
                    ctx.setFillColor(dotColor.cgColor)
                    ctx.fillEllipse(in: dotRect)
                }
            } else if let iconCG = spec.iconCG {
                let iconRect = CGRect(x: 15, y: (h - 21) * 0.5, width: 21, height: 21)
                AtlasItemMenuHandler.drawCGImage(iconCG, in: iconRect, ctx: ctx)
            }

            let chevronW = Self.chevronWidth
            let chevronX = w - Self.trailingInset - chevronW

            if spec.isDirectory, let chev = metrics.chevronImage {
                let chevRect = NSRect(
                    x: chevronX + (chevronW - chev.size.width) * 0.5,
                    y: (h - chev.size.height) * 0.5,
                    width: chev.size.width,
                    height: chev.size.height
                )
                chev.draw(in: chevRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }

            let nameX = Self.nameX
            let sizeW = min(spec.sizeWidth, max(0, chevronX - Self.sizeTrailingGap - nameX))
            let sizeX = chevronX - Self.sizeTrailingGap - sizeW
            if let sizeAttr = spec.sizeAttr, sizeW > 0 {
                let sizeRect = NSRect(x: sizeX, y: (h - metrics.sizeLineHeight) * 0.5, width: sizeW, height: metrics.sizeLineHeight)
                sizeAttr.attr.draw(with: sizeRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            }

            let nameW = max(0, sizeX - 4 - nameX)
            if let nameAttr = spec.nameAttr, nameW > 0 {
                let nameRect = NSRect(x: nameX, y: (h - metrics.nameLineHeight) * 0.5, width: nameW, height: metrics.nameLineHeight)
                nameAttr.attr.draw(with: nameRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            }
        }
    }
}
