import AppKit
import CoreImage
import CoreText
import QuartzCore
import SwiftUI

struct LiveScanNumber: View {
    let text: String
    let isLive: Bool
    let size: CGFloat
    let weight: Font.Weight
    let color: NSColor
    var minimumScale: CGFloat = 1
    var spoken: String? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if isLive {
                ScanNumberLine(text: text, font: .monospacedDigitSystemFont(
                    ofSize: size, weight: weight == .semibold ? .semibold : weight == .medium ? .medium : .regular
                ), color: color, minimumScale: minimumScale, animate: !reduceMotion)
                .accessibilityElement(children: .ignore)
            } else {
                Text(verbatim: text)
                    .font(.system(size: size, weight: weight))
                    .monospacedDigit()
                    .foregroundStyle(Color(nsColor: color))
                    .lineLimit(1)
                    .minimumScaleFactor(minimumScale)
            }
        }
        .accessibilityLabel(Text(verbatim: spoken ?? text))
    }
}

private struct ScanNumberLine: NSViewRepresentable {
    let text: String
    let font: NSFont
    let color: NSColor
    let minimumScale: CGFloat
    let animate: Bool

    func makeNSView(context: Context) -> ScanNumberLayerView {
        let view = ScanNumberLayerView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: ScanNumberLayerView, context: Context) {
        view.update(text: text, font: font, color: color, minimumScale: minimumScale, animate: animate)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ScanNumberLayerView, context: Context) -> CGSize? {
        nsView.fittingSize(width: proposal.width)
    }
}

private final class ScanNumberLayerView: NSView {
    private struct Run: Equatable {
        var text: String
        let digit: Bool
    }

    private let line = SilentLayer()
    private var textLayers: [ScanDigitLayer] = []
    private var runs: [Run] = []
    private var text = ""
    private var font: NSFont?
    private var color: NSColor?
    private var minimumScale: CGFloat = 1
    private var lineSize = CGSize.zero
    private var laidOutSize: CGSize?

    init() {
        super.init(frame: .zero)
        let root = SilentLayer()
        root.masksToBounds = true
        root.addSublayer(line)
        layer = root
        wantsLayer = true
        layerUsesCoreImageFilters = true
        line.anchorPoint = .zero
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func fittingSize(width proposedWidth: CGFloat?) -> CGSize {
        let width = min(lineSize.width, proposedWidth ?? lineSize.width)
        return CGSize(width: width, height: ceil(lineSize.height * scale(for: width)))
    }

    override func layout() {
        super.layout()
        guard bounds.size != laidOutSize else { return }
        placeLine()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 1
        stopAnimations()
        for layer in textLayers { layer.contentsScale = scale }
    }

    func update(text: String, font: NSFont, color: NSColor, minimumScale: CGFloat, animate: Bool) {
        let styleChanged = self.font != font || self.color != color
        let scaleChanged = self.minimumScale != minimumScale
        guard self.text != text || styleChanged || scaleChanged else {
            if !animate { stopAnimations() }
            return
        }
        self.text = text
        self.font = font
        self.color = color
        self.minimumScale = minimumScale

        var next: [Run] = []
        for character in text {
            let digit = character.isWholeNumber && character.unicodeScalars.allSatisfy {
                $0.properties.numericType == .decimal
            }
            if !digit, next.last?.digit == false {
                next[next.count - 1].text.append(character)
            } else {
                next.append(Run(text: String(character), digit: digit))
            }
        }
        let matchingStructure = !styleChanged && runs.count == next.count
            && zip(runs, next).allSatisfy { old, new in
                old.digit == new.digit && (old.digit || old.text == new.text)
            }
        let slide = animate && matchingStructure && !scaleChanged && laidOutSize == bounds.size
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        if !slide { stopAnimations() }
        while textLayers.count > next.count { textLayers.removeLast().removeFromSuperlayer() }
        while textLayers.count < next.count {
            let layer = ScanDigitLayer()
            layer.contentsScale = window?.backingScaleFactor ?? 1
            layer.masksToBounds = true
            layer.actions = ["contentsScale": NSNull()]
            line.addSublayer(layer)
            textLayers.append(layer)
        }

        var x: CGFloat = 0
        let height = ceil(font.ascender - font.descender + font.leading)
        for (index, run) in next.enumerated() {
            let layer = textLayers[index]
            if matchingStructure, runs[index] == run { continue }
            let string = NSAttributedString(string: run.text, attributes: attributes)
            if !matchingStructure {
                let width = CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(string as CFAttributedString), nil, nil, nil))
                layer.frame = CGRect(x: x, y: 0, width: width, height: height)
                x += width
            }
            if slide && run.digit {
                layer.replaceDigit(with: string, travel: min(3, 0.18 * font.pointSize), in: line)
            } else {
                layer.string = string
            }
        }
        runs = next
        if !matchingStructure { lineSize = CGSize(width: ceil(x), height: height) }
        if !matchingStructure || scaleChanged { placeLine() }
    }

    private func scale(for width: CGFloat) -> CGFloat {
        lineSize.width > 0 ? max(minimumScale, min(1, width / lineSize.width)) : 1
    }

    private func placeLine() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        laidOutSize = bounds.size
        stopAnimations()
        let scale = scale(for: bounds.width)
        line.bounds = CGRect(origin: .zero, size: lineSize)
        line.position = CGPoint(x: 0, y: (bounds.height - lineSize.height * scale) / 2)
        line.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
    }

    private func stopAnimations() {
        for layer in textLayers {
            layer.stopAnimations()
        }
    }
}

private final class ScanDigitLayer: CATextLayer {
    private weak var retiringGlyph: CATextLayer?

    func replaceDigit(with replacement: NSAttributedString, travel: CGFloat, in line: CALayer) {
        retiringGlyph?.removeFromSuperlayer()
        let visible = presentation() ?? self
        let outgoing = CATextLayer()
        outgoing.frame = frame
        outgoing.contentsScale = contentsScale
        outgoing.string = string
        outgoing.opacity = 0
        if let blur = CIFilter(name: "CIGaussianBlur") {
            blur.setValue(0.6, forKey: kCIInputRadiusKey)
            outgoing.filters = [blur]
        }
        line.insertSublayer(outgoing, below: self)
        retiringGlyph = outgoing

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak outgoing] in
            outgoing?.removeFromSuperlayer()
        }
        addAnimation(to: outgoing, keyPath: "position.y", from: visible.position.y,
                     to: position.y - travel, duration: 0.09)
        addAnimation(to: outgoing, keyPath: "opacity", from: CGFloat(visible.opacity),
                     to: 0, duration: 0.09)
        CATransaction.commit()

        string = replacement
        addAnimation(to: self, keyPath: "position.y", from: position.y + travel,
                     to: position.y, duration: 0.09)
        addAnimation(to: self, keyPath: "opacity", from: 0, to: 1, duration: 0.055)
    }

    func stopAnimations() {
        retiringGlyph?.removeFromSuperlayer()
        retiringGlyph = nil
        removeAnimation(forKey: "position.y")
        removeAnimation(forKey: "opacity")
    }

    private func addAnimation(to layer: CALayer, keyPath: String, from: CGFloat, to: CGFloat,
                              duration: CFTimeInterval) {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(animation, forKey: keyPath)
    }
}
