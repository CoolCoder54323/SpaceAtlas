import AppKit
import SwiftUI

@MainActor
class StageTransitionHost: NSView {
    private(set) var contentContainer: CALayer
    private var outgoingContainers: [CALayer] = []
    private var lastGeneration: Int?
    private var hasRenderedContent = false
    private(set) var backingScale: CGFloat = 2
    private var lastLaidOutSize: CGSize = .zero
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    override init(frame frameRect: NSRect) {
        let initialContainer = Self.makeContainer(bounds: CGRect(origin: .zero, size: frameRect.size))
        self.contentContainer = initialContainer
        super.init(frame: frameRect)

        let root = CALayer()
        root.masksToBounds = true
        root.isGeometryFlipped = true
        root.addSublayer(initialContainer)
        self.layer = root
        self.wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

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
            stageBackingScaleDidChange()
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

    override func layout() {
        super.layout()
        guard bounds.width > 0, bounds.height > 0 else { return }
        let targetBounds = CGRect(origin: .zero, size: bounds.size)
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        if contentContainer.bounds != targetBounds || contentContainer.position != center {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            contentContainer.bounds = targetBounds
            contentContainer.position = center
            CATransaction.commit()
        }
        if lastLaidOutSize != bounds.size {
            lastLaidOutSize = bounds.size
            stageBoundsDidChange()
        }
    }

    func stageBoundsDidChange() {}
    func stageBackingScaleDidChange() {}

    func synchronizeScene(
        generation: Int,
        direction: NavigationDirection,
        anchor: UnitPoint,
        hasContent: Bool,
        morph: ((CALayer, CALayer) -> Void)? = nil,
        build: (CALayer) -> Void,
        updateInPlace: (CALayer) -> Void
    ) {
        guard bounds.width > 0, bounds.height > 0 else {
            return
        }

        if lastGeneration == nil {
            lastGeneration = generation
            hasRenderedContent = hasContent
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            contentContainer.bounds = CGRect(origin: .zero, size: bounds.size)
            contentContainer.position = CGPoint(x: bounds.midX, y: bounds.midY)
            build(contentContainer)
            CATransaction.commit()
            return
        }

        if lastGeneration == generation {
            hasRenderedContent = hasRenderedContent || hasContent
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            updateInPlace(contentContainer)
            CATransaction.commit()
            return
        }

        lastGeneration = generation
        let shouldAnimate = hasRenderedContent
            && hasContent
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        hasRenderedContent = hasContent

        if !shouldAnimate {
            clearOutgoing()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            contentContainer.sublayers?.forEach { $0.removeFromSuperlayer() }
            build(contentContainer)
            CATransaction.commit()
            return
        }

        while outgoingContainers.count >= 2 {
            let oldest = outgoingContainers.removeFirst()
            oldest.removeAllAnimations()
            oldest.removeFromSuperlayer()
        }

        let outgoing = contentContainer
        outgoingContainers.append(outgoing)
        let incoming = Self.makeContainer(bounds: CGRect(origin: .zero, size: bounds.size))
        incoming.position = CGPoint(x: bounds.midX, y: bounds.midY)

        let outgoingPresentation = outgoing.presentation()
        let timing = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
        let fadeTiming = CAMediaTimingFunction(name: .easeOut)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self, weak outgoing] in
            MainActor.assumeIsolated {
                guard let outgoing else { return }
                outgoing.removeAllAnimations()
                outgoing.removeFromSuperlayer()
                self?.outgoingContainers.removeAll { $0 === outgoing }
            }
        }

        build(incoming)
        contentContainer = incoming
        layer?.insertSublayer(incoming, above: outgoing)
        if let morph {
            morph(outgoing, incoming)
            CATransaction.commit()
            return
        }

        let dx = (anchor.x - 0.5) * bounds.width
        let dy = (anchor.y - 0.5) * bounds.height
        let outTransform = Self.scaleTransform(direction == .forward ? 1.28 : 0.80, dx: dx, dy: dy)
        let inStartTransform = Self.scaleTransform(direction == .forward ? 0.78 : 1.24, dx: dx, dy: dy)
        let outDuration = 0.43
        let inDuration = 0.43
        let outFadeDuration = 0.36
        let inFadeDuration = 0.36

        let outScaleAnim = CABasicAnimation(keyPath: "transform")
        outScaleAnim.fromValue = outgoingPresentation?.transform ?? outgoing.transform
        outScaleAnim.toValue = outTransform
        outScaleAnim.duration = outDuration
        outScaleAnim.timingFunction = timing

        let outFade = CABasicAnimation(keyPath: "opacity")
        outFade.fromValue = outgoingPresentation?.opacity ?? outgoing.opacity
        outFade.toValue = Float(0)
        outFade.duration = outFadeDuration
        outFade.timingFunction = fadeTiming

        outgoing.opacity = 0
        outgoing.transform = outTransform
        outgoing.add(outScaleAnim, forKey: "navScale")
        outgoing.add(outFade, forKey: "navFade")

        let inScaleAnim = CABasicAnimation(keyPath: "transform")
        inScaleAnim.fromValue = inStartTransform
        inScaleAnim.toValue = CATransform3DIdentity
        inScaleAnim.duration = inDuration
        inScaleAnim.timingFunction = timing

        let inFade = CABasicAnimation(keyPath: "opacity")
        inFade.fromValue = Float(0)
        inFade.toValue = Float(1)
        inFade.duration = inFadeDuration
        inFade.timingFunction = fadeTiming

        incoming.opacity = 1
        incoming.transform = CATransform3DIdentity
        incoming.add(inScaleAnim, forKey: "navScale")
        incoming.add(inFade, forKey: "navFade")

        CATransaction.commit()
    }

    func updateContentContainerScale() {
        for sub in contentContainer.sublayers ?? [] {
            updateScaleRecursively(sub)
        }
    }

    /// For tests only: apply a hover point immediately, bypassing animation pauses.
    /// Subclasses that implement hover tracking override this.
    func trackPointerImmediate(_ point: CGPoint) {}

    private func updateScaleRecursively(_ layer: CALayer) {
        if !(layer is CAGradientLayer) {
            layer.contentsScale = backingScale
        }
        for child in layer.sublayers ?? [] {
            updateScaleRecursively(child)
        }
    }

    private func clearOutgoing() {
        for layer in outgoingContainers {
            layer.removeAllAnimations()
            layer.removeFromSuperlayer()
        }
        outgoingContainers.removeAll()
    }

    private static func makeContainer(bounds: CGRect) -> CALayer {
        let layer = CALayer()
        layer.bounds = CGRect(origin: .zero, size: bounds.size)
        layer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        return layer
    }

    private static func scaleTransform(_ scale: CGFloat, dx: CGFloat, dy: CGFloat) -> CATransform3D {
        var t = CATransform3DIdentity
        t = CATransform3DTranslate(t, dx, dy, 0)
        t = CATransform3DScale(t, scale, scale, 1)
        t = CATransform3DTranslate(t, -dx, -dy, 0)
        return t
    }
}

@MainActor
final class AtlasItemMenuHandler: NSObject {
    weak var model: AtlasModel?

    func populate(_ menu: NSMenu, model: AtlasModel, index: Int) {
        menu.removeAllItems()
        self.model = model
        guard let result = model.result, result.nodes.indices.contains(index) else { return }
        let item = result.nodes[index]

        if item.kind == .directory || item.kind == .file {
            let title = item.kind == .directory ? "Open Folder" : "Preview"
            let openItem = NSMenuItem(title: title, action: #selector(menuOpen(_:)), keyEquivalent: "")
            openItem.target = self
            openItem.tag = index
            openItem.isEnabled = item.identity != nil
            menu.addItem(openItem)
        }
        let revealItem = NSMenuItem(title: "Reveal in Finder", action: #selector(menuReveal(_:)), keyEquivalent: "")
        revealItem.target = self
        revealItem.tag = index
        revealItem.isEnabled = item.identity != nil
        menu.addItem(revealItem)

        if let candidate = model.candidate(index) {
            let collectItem = NSMenuItem(title: "Add to Collection", action: #selector(menuCollect(_:)), keyEquivalent: "")
            collectItem.target = self
            collectItem.tag = index
            collectItem.isEnabled = !model.isCollected(candidate)
            menu.addItem(collectItem)
        }
    }

    @objc private func menuOpen(_ sender: NSMenuItem) { model?.open(sender.tag) }
    @objc private func menuReveal(_ sender: NSMenuItem) { model?.reveal(sender.tag) }
    @objc private func menuCollect(_ sender: NSMenuItem) { model?.stage(sender.tag) }

    nonisolated static func tintedSymbolImage(
        named name: String,
        pointSize: CGFloat,
        weight: NSFont.Weight,
        color: NSColor
    ) -> NSImage? {
        let cfg = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        guard let sym = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(cfg) else { return nil }
        return NSImage(size: sym.size, flipped: false) { r in
            sym.draw(in: r)
            color.set()
            r.fill(using: .sourceAtop)
            return true
        }
    }

    nonisolated static func drawFlipped(in layer: CALayer, ctx: CGContext, body: (CGContext) -> Void) {
        ctx.saveGState()
        if !layer.contentsAreFlipped() {
            ctx.translateBy(x: 0, y: layer.bounds.height)
            ctx.scaleBy(x: 1, y: -1)
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        body(ctx)
        NSGraphicsContext.restoreGraphicsState()
        ctx.restoreGState()
    }

    nonisolated static func drawCGImage(_ image: CGImage, in rect: CGRect, ctx: CGContext, alpha: CGFloat = 1) {
        ctx.saveGState()
        if alpha < 1 { ctx.setAlpha(alpha) }
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(origin: .zero, size: rect.size))
        ctx.restoreGState()
    }
}

class SilentLayer: CALayer {
    override init() { super.init() }
    override init(layer: Any) { super.init(layer: layer) }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    override func action(forKey event: String) -> (any CAAction)? { NSNull() }
}

class SilentGradientLayer: CAGradientLayer {
    override init() { super.init() }
    override init(layer: Any) { super.init(layer: layer) }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    override func action(forKey event: String) -> (any CAAction)? { NSNull() }
}

class SilentShapeLayer: CAShapeLayer {
    override init() { super.init() }
    override init(layer: Any) { super.init(layer: layer) }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    override func action(forKey event: String) -> (any CAAction)? { NSNull() }
}

final class StageEmptyLayer: SilentLayer {
    private let symbolName: String
    private let textColor: NSColor
    private var title: String
    private var subtitle: String?

    init(symbolName: String, title: String, subtitle: String?, textColor: NSColor, scale: CGFloat) {
        self.symbolName = symbolName
        self.title = title
        self.subtitle = subtitle
        self.textColor = textColor
        super.init()
        contentsScale = scale
        isOpaque = false
        setNeedsDisplay()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func update(title: String, subtitle: String?) {
        guard self.title != title || self.subtitle != subtitle else { return }
        self.title = title
        self.subtitle = subtitle
        setNeedsDisplay()
    }

    override func draw(in ctx: CGContext) {
        AtlasItemMenuHandler.drawFlipped(in: self, ctx: ctx) { _ in
            let titleAttr = NSAttributedString(
                string: title,
                attributes: [.font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: textColor]
            )
            let subAttr: NSAttributedString? = subtitle.map {
                NSAttributedString(string: $0, attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: textColor])
            }
            let sym = AtlasItemMenuHandler.tintedSymbolImage(
                named: symbolName, pointSize: 25, weight: .regular, color: textColor
            )
            let titleSz = titleAttr.size()
            let subSz = subAttr?.size() ?? .zero
            let symH = sym?.size.height ?? 0
            var totalH = symH + 9 + titleSz.height
            if subAttr != nil { totalH += 9 + subSz.height }

            var y = (bounds.height - totalH) * 0.5
            if let sym {
                sym.draw(in: NSRect(x: (bounds.width - sym.size.width) * 0.5, y: y, width: sym.size.width, height: sym.size.height),
                         from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                y += symH + 9
            }
            titleAttr.draw(at: NSPoint(x: (bounds.width - titleSz.width) * 0.5, y: y))
            if let subAttr {
                y += titleSz.height + 9
                subAttr.draw(at: NSPoint(x: (bounds.width - subSz.width) * 0.5, y: y))
            }
        }
    }
}
