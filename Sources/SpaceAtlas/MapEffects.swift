import AppKit

/// One-shot effects use presentation layers only. The measured rectangles
/// remain the source of truth for layout, accessibility and navigation.
@MainActor
enum MapEffects {
    private static func frames(_ key: String, _ values: [Any], at times: [NSNumber]) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: key)
        animation.values = values
        animation.keyTimes = times
        animation.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: times.count - 1)
        return animation
    }

    private static func play(_ layers: [CAAnimation], on layer: CALayer, key: String,
                             duration: CFTimeInterval, delay: CFTimeInterval = 0) {
        let group = CAAnimationGroup()
        group.animations = layers
        group.duration = duration
        group.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + delay
        group.fillMode = .backwards
        layer.add(group, forKey: key)
    }

    static func pop(_ tile: CALayer, in overlay: CALayer) {
        let center = tile.position
        let reach = min(84, max(26, min(tile.bounds.width, tile.bounds.height) * 0.32))
        let burst = CALayer()
        burst.position = center
        burst.zPosition = tile.zPosition + 1
        overlay.addSublayer(burst)
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak tile, weak burst] in
            tile?.removeFromSuperlayer()
            burst?.removeFromSuperlayer()
        }
        tile.opacity = 0
        tile.borderColor = AtlasColor.goldNS.cgColor
        play([
            frames("transform.scale", [1, 1.035, 0.12, 0.01], at: [0, 0.23, 0.82, 1]),
            frames("opacity", [0.63, 1, 0.88, 0], at: [0, 0.23, 0.65, 1]),
            frames("cornerRadius", [6, 12, min(tile.bounds.width, tile.bounds.height) / 2], at: [0, 0.2, 1]),
            frames("borderWidth", [1, 3, 7], at: [0, 0.28, 1])
        ], on: tile, key: "collection.pop", duration: 0.36)
        sparks(in: burst, reach: reach, delay: 0.19)
        CATransaction.commit()
    }

    static func sparks(in burst: CALayer, reach: CGFloat, delay: Double) {
        for index in 0..<14 {
            let angle = Double(index) * .pi / 7
            let length = reach * (index.isMultiple(of: 2) ? 1.1 : 0.72)
            let spark = CALayer()
            spark.bounds = CGRect(x: 0, y: 0, width: length * 0.21, height: 2.4)
            spark.cornerRadius = 1.2
            spark.opacity = 0
            spark.backgroundColor = (index.isMultiple(of: 3) ? AtlasColor.ivoryNS : AtlasColor.goldNS).cgColor
            spark.setAffineTransform(CGAffineTransform(rotationAngle: angle))
            burst.addSublayer(spark)
            play([
                frames("position", [CGPoint.zero, CGPoint(x: cos(angle) * length, y: sin(angle) * length)], at: [0, 1]),
                frames("opacity", [0, 1, 0], at: [0, 0.26, 1]),
                frames("transform.scale", [0.3, 1, 0.06], at: [0, 0.43, 1])
            ], on: spark, key: "collection.spark", duration: 0.46, delay: delay)
        }
    }

    static let refreshDuration = 1.22

    static func retire(_ container: CALayer) {
        container.opacity = 0
        play([
            frames("opacity", [1, 0.8, 0], at: [0, 0.34, 1]),
            frames("transform.scale", [1, 0.86], at: [0, 1])
        ], on: container, key: "treemap.retire", duration: 0.26)
    }

    static func repopulate(_ tile: CALayer, in canvas: CGRect) {
        // A wave crosses the measured layout from the refresh button down to
        // the opposite corner, independent of the number of visible tiles.
        let distance = hypot(1 - tile.position.x / canvas.width, tile.position.y / canvas.height)
        let delay = 0.18 + 0.27 * distance
        let glint = AtlasColor.goldNS.cgColor
        play([
            frames("transform.scale", [0.14, 1.018, 0.986, 1], at: [0, 0.64, 0.84, 1]),
            frames("opacity", [0, 0.9, 1], at: [0, 0.40, 1]),
            frames("cornerRadius", [min(tile.bounds.width, tile.bounds.height) * 0.5, 6, 6], at: [0, 0.64, 1]),
            frames("borderColor", [glint, glint, tile.borderColor ?? glint], at: [0, 0.52, 1]),
            frames("borderWidth", [3, 2, 1], at: [0, 0.52, 1])
        ], on: tile, key: "treemap.repopulate", duration: 0.65, delay: delay)
    }
}
