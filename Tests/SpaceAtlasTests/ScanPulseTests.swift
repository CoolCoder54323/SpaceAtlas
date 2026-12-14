import AppKit
import QuartzCore
import Testing
@testable import SpaceAtlas

@MainActor
@Test(arguments: [false, true])
func scanPulseUpdatesFillWithoutRestartingProgress(reduceMotion: Bool) throws {
    let view = ScanPulseLayerView()
    view.frame = NSRect(x: 0, y: 0, width: 100, height: 4)
    view.update(fraction: nil, complete: false, reduceMotion: reduceMotion)

    let unknown = try #require(gradient(in: view))
    let sweep = unknown.superlayer?.animation(forKey: "sweep") as? CABasicAnimation
    #expect(unknown.bounds.width == (reduceMotion ? 32 : 35))
    if reduceMotion {
        #expect(sweep == nil)
    } else {
        #expect(sweep?.keyPath == "position.x")
        #expect(sweep?.repeatCount == .infinity)
    }

    view.update(fraction: 0.05, complete: false, reduceMotion: reduceMotion)
    let measured = try #require(gradient(in: view))
    #expect(measured.bounds.width == 5)
    #expect(measured.superlayer?.animation(forKey: "sweep") == nil)
    let progress = measured.animation(forKey: "progress") as? CABasicAnimation
    #expect(progress?.keyPath == (reduceMotion ? nil : "bounds.size.width"))

    // Reapplying the minimum target keeps its width. Removing the animation
    // first lets us detect whether the update installs it again.
    measured.removeAnimation(forKey: "progress")
    view.update(fraction: 0.05, complete: false, reduceMotion: reduceMotion)
    let unchanged = try #require(gradient(in: view))
    #expect(unchanged === measured)
    #expect(unchanged.bounds.width == 5)
    #expect(unchanged.animation(forKey: "progress") == nil)

    view.update(fraction: 1, complete: true, reduceMotion: reduceMotion)
    let complete = try #require(gradient(in: view))
    #expect(complete.bounds.width == 100)
    #expect((complete.animation(forKey: "progress") != nil) == !reduceMotion)
}

@MainActor
private func gradient(in view: NSView) -> CAGradientLayer? {
    func find(in layer: CALayer) -> CAGradientLayer? {
        if let gradient = layer as? CAGradientLayer { return gradient }
        return layer.sublayers?.lazy.compactMap { find(in: $0) }.first
    }

    if let layer = view.layer, let gradient = find(in: layer) { return gradient }
    return view.subviews.lazy.compactMap { gradient(in: $0) }.first
}
