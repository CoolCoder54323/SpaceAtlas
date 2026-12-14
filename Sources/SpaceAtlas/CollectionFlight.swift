import AppKit
import SwiftUI

struct CollectionTargetRectKey: PreferenceKey {
    static let defaultValue: CGRect = .zero

    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

private struct CollectionFlightEnvironmentKey: EnvironmentKey {
    static let defaultValue: CollectionFlightCoordinator? = nil
}

extension EnvironmentValues {
    var collectionFlight: CollectionFlightCoordinator? {
        get { self[CollectionFlightEnvironmentKey.self] }
        set { self[CollectionFlightEnvironmentKey.self] = newValue }
    }
}

/// Coordinates treemap trash-to-collection animations across the window overlay.
@MainActor
@Observable
final class CollectionFlightCoordinator {
    @ObservationIgnored weak var overlayView: CollectionFlightOverlayView?
    var targetRect: CGRect = .zero
    private(set) var arrivalCount = 0
    private(set) var inFlight: [URL: UUID] = [:]
    private var approaching = Set<UUID>()
    var catching: Bool { !approaching.isEmpty }
    static let lift: CGFloat = 14

    func launch(
        item: URL,
        from sourceRect: CGRect,
        gradient: AtlasRankGradient,
        icon: CGImage?,
        reduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
        feedback: @escaping (AtlasCue) -> Void
    ) {
        guard !reduceMotion, let overlayView, overlayView.layer != nil else {
            notifyArrival()
            feedback(.collect)
            return
        }
        let token = UUID()
        inFlight[item] = token
        // Rise just before contact. Multiple overlapping flights share one lifted tray.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(CollectionFlightAnimator.totalDuration - 0.44))
            guard let self, inFlight[item] == token else { return }
            approaching.insert(token)
        }
        let target = targetPoint(in: overlayView.bounds)
        feedback(.gather)
        overlayView.launchFlight(from: sourceRect, to: target, gradient: gradient, icon: icon) { [weak self] in
            guard let self else { return }
            approaching.remove(token)
            guard inFlight[item] == token else { return }
            inFlight[item] = nil
            notifyArrival()
            feedback(.land)
        }
    }

    func targetPoint(in bounds: CGRect) -> CGPoint {
        if targetRect.width > 0, targetRect.height > 0 {
            return CGPoint(x: targetRect.midX, y: targetRect.midY - Self.lift)
        }
        return CGPoint(x: 28, y: max(24, bounds.height - 28))
    }

    func notifyArrival() {
        arrivalCount += 1
    }
}

struct CollectionTray: View {
    let model: AtlasModel
    @Environment(\.collectionFlight) private var flight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        let raised = flight?.catching == true && !reduceMotion
        let guiding = model.tour.guidingMap
        let items = guiding ? model.tour.practice?.map.collection ?? [] : model.collection
        let count = items.count { flight?.inFlight[$0.id] == nil }
        Button {
            if guiding { model.tour.openReview() }
            else { model.showCollection = true }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: count == 0 ? "tray" : "tray.full.fill")
                    .font(.system(size: 16, weight: .medium))
                    .frame(width: 22)
                    .foregroundStyle(AtlasColor.gold)
                    .scaleEffect(raised || pulse ? 1.23 : 1)
                Text("Collection").font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 0)
                Text(count.formatted())
                    .contentTransition(.numericText(value: Double(count)))
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(AtlasColor.canvas)
                    .padding(.horizontal, 6)
                    .frame(minWidth: 22, minHeight: 22)
                    .background(AtlasColor.sunlight, in: Capsule())
                    .scaleEffect(pulse ? 1.18 : 1)
            }
            .padding(.horizontal, 10)
            .frame(height: 46)
            .background {
                RoundedRectangle(cornerRadius: 11)
                    .fill(LinearGradient(colors: [AtlasColor.panel, AtlasColor.rail],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                AtlasGrain().opacity(0.52).clipShape(RoundedRectangle(cornerRadius: 11))
                RoundedRectangle(cornerRadius: 11).fill(AtlasColor.gold.opacity(pulse ? 0.24 : 0))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 11)
                    .strokeBorder(AtlasColor.gold.opacity(raised || pulse ? 0.95 : 0.32))
            }
            .shadow(color: AtlasColor.gold.opacity(raised || pulse ? 0.36 : 0), radius: 9)
        }
        .buttonStyle(AtlasRowStyle())
        .disabled(guiding && (!model.tour.readyToReview || count != items.count))
        .accessibilityIdentifier("openCollection")
        .offset(y: raised ? -CollectionFlightCoordinator.lift : 0)
        .animation(reduceMotion ? nil : .spring(duration: raised ? 0.34 : 0.53, bounce: raised ? 0.14 : 0.40), value: raised)
        .animation(reduceMotion ? nil : .spring(duration: 0.30, bounce: 0.32), value: pulse)
        .task(id: flight?.arrivalCount) {
            guard !reduceMotion, (flight?.arrivalCount ?? 0) > 0 else { return }
            pulse = true
            do { try await Task.sleep(for: .milliseconds(240)) } catch { return }
            pulse = false
        }
        // Measure the resting anchor outside the animated offset to avoid feedback.
        .background {
            GeometryReader { proxy in
                let rect = proxy.frame(in: .named("atlasWindow"))
                Color.clear.preference(key: CollectionTargetRectKey.self,
                    value: CGRect(x: rect.minX + 10, y: rect.midY - 11, width: 22, height: 22))
            }
        }
    }
}

struct CollectionFlightOverlay: NSViewRepresentable {
    let coordinator: CollectionFlightCoordinator

    func makeNSView(context: Context) -> CollectionFlightOverlayView {
        let view = CollectionFlightOverlayView(frame: .zero)
        coordinator.overlayView = view
        return view
    }

    func updateNSView(_ view: CollectionFlightOverlayView, context: Context) {
        if coordinator.overlayView !== view {
            coordinator.overlayView = view
        }
    }
}

@MainActor
final class CollectionFlightOverlayView: NSView {
    private var activeFlights: [CALayer] = []

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let root = CALayer()
        root.isGeometryFlipped = true
        root.masksToBounds = true
        root.zPosition = 999
        layer = root
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func launchFlight(
        from sourceRect: CGRect,
        to targetPoint: CGPoint,
        gradient: AtlasRankGradient,
        icon: CGImage?,
        completion: (@MainActor () -> Void)? = nil
    ) {
        guard let root = layer else { return }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let carrier = CollectionFlightAnimator.launch(
            in: root,
            scale: scale,
            from: sourceRect,
            to: targetPoint,
            gradient: gradient,
            icon: icon
        ) { [weak self] carrier in
            self?.activeFlights.removeAll { $0 === carrier }
            completion?()
        }
        activeFlights.append(carrier)
    }

    var currentFlights: [CALayer] { activeFlights }
}

/// Animates a collected treemap square through three phases:
/// 1) shrink into a small square, 2) morph smaller into a glowing circle dot,
/// 3) fly along a curved arc to the Collection tray.
enum CollectionFlightAnimator {
    static let squareDuration: CFTimeInterval = 0.60
    static let morphDuration: CFTimeInterval = 0.48
    static let shapeDuration: CFTimeInterval = squareDuration + morphDuration
    static let flightDelay: CFTimeInterval = 1.02
    static let flightDuration: CFTimeInterval = 1.26
    static let totalDuration: CFTimeInterval = flightDelay + flightDuration

    static func smallSquareSide(for sourceRect: CGRect) -> CGFloat {
        min(34, max(20, min(sourceRect.width, sourceRect.height) * 0.45))
    }

    static let dotDiameter: CGFloat = 11

    @MainActor
    @discardableResult
    static func launch(
        in parentLayer: CALayer,
        scale: CGFloat,
        from sourceRect: CGRect,
        to targetPoint: CGPoint,
        gradient: AtlasRankGradient,
        icon: CGImage?,
        completion: @escaping @MainActor (CALayer) -> Void
    ) -> CALayer {
        let safeSource = CGRect(
            x: sourceRect.minX,
            y: sourceRect.minY,
            width: max(dotDiameter, sourceRect.width),
            height: max(dotDiameter, sourceRect.height)
        )
        let startCenter = CGPoint(x: safeSource.midX, y: safeSource.midY)
        let squareSide = smallSquareSide(for: safeSource)
        let squareTime = NSNumber(value: squareDuration / shapeDuration)

        let carrier = CALayer()
        carrier.name = "collectionFlightCarrier"
        carrier.bounds = .zero
        carrier.position = startCenter
        carrier.masksToBounds = false
        carrier.contentsScale = scale
        carrier.zPosition = 999

        let glow = makeGlowLayer(scale: scale)
        carrier.addSublayer(glow)

        let shape = makeShapeLayer(size: safeSource.size, gradient: gradient, scale: scale)
        carrier.addSublayer(shape)

        let iconLayer = makeIconLayer(icon: icon, scale: scale)
        if let iconLayer { carrier.addSublayer(iconLayer) }

        parentLayer.addSublayer(carrier)

        let startTime = parentLayer.convertTime(CACurrentMediaTime(), from: nil)
        let easeOut = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
        let easeInOut = CAMediaTimingFunction(name: .easeInEaseOut)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak carrier] in
            MainActor.assumeIsolated {
                guard let carrier else { return }
                carrier.removeFromSuperlayer()
                completion(carrier)
            }
        }

        addShapeAnimations(
            to: shape,
            sourceSize: safeSource.size,
            squareSide: squareSide,
            squareTime: squareTime,
            gradient: gradient,
            beginTime: startTime,
            easeOut: easeOut,
            easeInOut: easeInOut
        )

        if let iconLayer {
            addIconAnimations(
                to: iconLayer,
                sourceSize: safeSource.size,
                squareSide: squareSide,
                squareTime: squareTime,
                beginTime: startTime,
                easeOut: easeOut,
                easeInOut: easeInOut
            )
        }

        addGlowAnimations(to: glow, beginTime: startTime)
        addFlightAnimations(to: carrier, from: startCenter, to: targetPoint, beginTime: startTime)

        CATransaction.commit()
        return carrier
    }

    private static func makeGlowLayer(scale: CGFloat) -> CAGradientLayer {
        let glow = CAGradientLayer()
        glow.name = "collectionFlightGlow"
        glow.type = .radial
        glow.bounds = CGRect(x: 0, y: 0, width: 38, height: 38)
        glow.position = .zero
        glow.startPoint = CGPoint(x: 0.5, y: 0.5)
        glow.endPoint = CGPoint(x: 1, y: 1)
        glow.colors = [
            AtlasColor.nsColor(rgb: 0xFFF4CA, alpha: 0.92).cgColor,
            AtlasColor.goldNS.withAlphaComponent(0.45).cgColor,
            AtlasColor.goldNS.withAlphaComponent(0).cgColor,
        ]
        glow.locations = [0, 0.38, 1]
        glow.opacity = 0
        glow.contentsScale = scale
        glow.zPosition = 0
        return glow
    }

    private static func makeShapeLayer(size: CGSize, gradient: AtlasRankGradient, scale: CGFloat) -> CAGradientLayer {
        let shape = CAGradientLayer()
        shape.name = "collectionFlightShape"
        shape.type = .radial
        shape.startPoint = CGPoint(x: 0.09, y: -0.12)
        shape.endPoint = CGPoint(x: 1.18, y: 1.04)
        shape.locations = [0.0, 0.49, 1.0]
        shape.bounds = CGRect(origin: .zero, size: size)
        shape.position = .zero
        shape.cornerRadius = 6
        shape.masksToBounds = true
        shape.borderWidth = 1.5
        shape.borderColor = AtlasColor.goldNS.withAlphaComponent(0.8).cgColor
        shape.colors = gradient.cgColors
        shape.contentsScale = scale
        shape.zPosition = 1
        return shape
    }

    private static func makeIconLayer(icon: CGImage?, scale: CGFloat) -> CALayer? {
        guard let icon else { return nil }
        let layer = CALayer()
        layer.name = "collectionFlightIcon"
        layer.contents = icon
        layer.contentsGravity = .resizeAspect
        layer.bounds = CGRect(x: 0, y: 0, width: 28, height: 28)
        layer.position = .zero
        layer.contentsScale = scale
        layer.zPosition = 2
        return layer
    }

    private static func goldOrbColors(matching count: Int) -> [CGColor] {
        let orbPalette: [CGColor] = [
            AtlasColor.nsColor(rgb: 0xFFF8D8).cgColor,
            AtlasColor.goldNS.cgColor,
            AtlasColor.nsColor(rgb: 0xFF9F54).cgColor,
        ]
        if count == orbPalette.count { return orbPalette }
        if count <= 1 { return [orbPalette[0]] }
        return (0..<count).map { index in
            orbPalette[min(orbPalette.count - 1, index)]
        }
    }

    private static func addShapeAnimations(
        to shape: CAGradientLayer,
        sourceSize: CGSize,
        squareSide: CGFloat,
        squareTime: NSNumber,
        gradient: AtlasRankGradient,
        beginTime: CFTimeInterval,
        easeOut: CAMediaTimingFunction,
        easeInOut: CAMediaTimingFunction
    ) {
        let startBounds = CGRect(origin: .zero, size: sourceSize)
        let squareBounds = CGRect(origin: .zero, size: CGSize(width: squareSide, height: squareSide))
        let dotBounds = CGRect(origin: .zero, size: CGSize(width: dotDiameter, height: dotDiameter))
        let orbColors = goldOrbColors(matching: gradient.cgColors.count)
        let keyTimes: [NSNumber] = [0, squareTime, 1]
        let functions = [easeOut, easeInOut]

        let boundsAnim = CAKeyframeAnimation(keyPath: "bounds")
        boundsAnim.values = [NSValue(rect: startBounds), NSValue(rect: squareBounds), NSValue(rect: dotBounds)]
        boundsAnim.keyTimes = keyTimes
        boundsAnim.timingFunctions = functions

        let cornerAnim = CAKeyframeAnimation(keyPath: "cornerRadius")
        cornerAnim.values = [6, 8, dotDiameter * 0.5]
        cornerAnim.keyTimes = keyTimes
        cornerAnim.timingFunctions = functions

        let borderAnim = CAKeyframeAnimation(keyPath: "borderWidth")
        borderAnim.values = [1.5, 1.5, 0]
        borderAnim.keyTimes = keyTimes
        borderAnim.timingFunctions = functions

        let colorsAnim = CAKeyframeAnimation(keyPath: "colors")
        colorsAnim.values = [gradient.cgColors, gradient.cgColors, orbColors]
        colorsAnim.keyTimes = keyTimes
        colorsAnim.timingFunctions = functions

        let startPointAnim = CAKeyframeAnimation(keyPath: "startPoint")
        startPointAnim.values = [
            NSValue(point: CGPoint(x: 0.09, y: -0.12)),
            NSValue(point: CGPoint(x: 0.09, y: -0.12)),
            NSValue(point: CGPoint(x: 0.5, y: 0.5)),
        ]
        startPointAnim.keyTimes = keyTimes
        startPointAnim.timingFunctions = functions

        let endPointAnim = CAKeyframeAnimation(keyPath: "endPoint")
        endPointAnim.values = [
            NSValue(point: CGPoint(x: 1.18, y: 1.04)),
            NSValue(point: CGPoint(x: 1.18, y: 1.04)),
            NSValue(point: CGPoint(x: 1.0, y: 1.0)),
        ]
        endPointAnim.keyTimes = keyTimes
        endPointAnim.timingFunctions = functions

        let group = CAAnimationGroup()
        group.animations = [boundsAnim, cornerAnim, borderAnim, colorsAnim, startPointAnim, endPointAnim]
        group.duration = shapeDuration
        group.beginTime = beginTime
        group.fillMode = .both
        group.isRemovedOnCompletion = false

        shape.bounds = dotBounds
        shape.cornerRadius = dotDiameter * 0.5
        shape.borderWidth = 0
        shape.colors = orbColors
        shape.startPoint = CGPoint(x: 0.5, y: 0.5)
        shape.endPoint = CGPoint(x: 1.0, y: 1.0)
        shape.add(group, forKey: "collection.shape")
    }

    private static func addIconAnimations(
        to iconLayer: CALayer,
        sourceSize: CGSize,
        squareSide: CGFloat,
        squareTime: NSNumber,
        beginTime: CFTimeInterval,
        easeOut: CAMediaTimingFunction,
        easeInOut: CAMediaTimingFunction
    ) {
        let initialScale = min(1.5, max(0.75, min(sourceSize.width, sourceSize.height) / 56))
        let midScale = squareSide * 0.54 / 28

        let scaleAnim = CAKeyframeAnimation(keyPath: "transform.scale")
        scaleAnim.values = [initialScale, midScale, 0.15]
        scaleAnim.keyTimes = [0, squareTime, 1]
        scaleAnim.timingFunctions = [easeOut, easeInOut]

        let fadeEnd = NSNumber(value: min(0.95, squareTime.doubleValue + 0.34))
        let opacityAnim = CAKeyframeAnimation(keyPath: "opacity")
        opacityAnim.values = [1, 0.85, 0, 0]
        opacityAnim.keyTimes = [0, squareTime, fadeEnd, 1]

        let group = CAAnimationGroup()
        group.animations = [scaleAnim, opacityAnim]
        group.duration = shapeDuration
        group.beginTime = beginTime
        group.fillMode = .both
        group.isRemovedOnCompletion = false

        iconLayer.opacity = 0
        iconLayer.add(group, forKey: "collection.icon")
    }

    private static func addGlowAnimations(to glow: CAGradientLayer, beginTime: CFTimeInterval) {
        let opacityAnim = CAKeyframeAnimation(keyPath: "opacity")
        opacityAnim.values = [0, 0.25, 1.0, 0.95, 0]
        opacityAnim.keyTimes = [0, 0.25, 0.48, 0.88, 1]

        let scaleAnim = CAKeyframeAnimation(keyPath: "transform.scale")
        scaleAnim.values = [0.35, 0.85, 1.15, 0.95, 0.45]
        scaleAnim.keyTimes = [0, 0.25, 0.50, 0.86, 1]

        let group = CAAnimationGroup()
        group.animations = [opacityAnim, scaleAnim]
        group.duration = totalDuration
        group.beginTime = beginTime
        group.fillMode = .both
        group.isRemovedOnCompletion = false

        glow.opacity = 0
        glow.add(group, forKey: "collection.glow")
    }

    private static func addFlightAnimations(
        to carrier: CALayer,
        from start: CGPoint,
        to target: CGPoint,
        beginTime: CFTimeInterval
    ) {
        let pathAnim = CAKeyframeAnimation(keyPath: "position")
        pathAnim.path = flightPath(from: start, to: target)
        pathAnim.duration = flightDuration
        pathAnim.beginTime = beginTime + flightDelay
        pathAnim.timingFunction = CAMediaTimingFunction(controlPoints: 0.42, 0.0, 0.22, 1.0)
        pathAnim.fillMode = .both
        pathAnim.isRemovedOnCompletion = false

        let shrinkScale = CABasicAnimation(keyPath: "transform.scale")
        shrinkScale.fromValue = 1.0
        shrinkScale.toValue = 0.50

        let shrinkOpacity = CABasicAnimation(keyPath: "opacity")
        shrinkOpacity.fromValue = 1.0
        shrinkOpacity.toValue = 0.0

        let arriveGroup = CAAnimationGroup()
        arriveGroup.animations = [shrinkScale, shrinkOpacity]
        arriveGroup.duration = 0.09
        arriveGroup.beginTime = beginTime + totalDuration - 0.09
        arriveGroup.timingFunction = CAMediaTimingFunction(name: .easeIn)
        arriveGroup.fillMode = .forwards
        arriveGroup.isRemovedOnCompletion = false

        carrier.position = target
        carrier.add(pathAnim, forKey: "collection.flight")
        carrier.add(arriveGroup, forKey: "collection.arrive")
    }

    private static func flightPath(from start: CGPoint, to end: CGPoint) -> CGPath {
        let path = CGMutablePath()
        path.move(to: start)
        let dx = end.x - start.x
        let dy = end.y - start.y
        let control1 = CGPoint(
            x: start.x + dx * 0.28,
            y: min(start.y, end.y) - max(28, abs(dx) * 0.14)
        )
        let control2 = CGPoint(
            x: end.x + abs(dx) * 0.16,
            y: end.y - max(22, abs(dy) * 0.22)
        )
        path.addCurve(to: end, control1: control1, control2: control2)
        return path
    }
}
