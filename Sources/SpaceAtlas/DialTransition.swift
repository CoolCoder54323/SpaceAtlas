import SwiftUI

/// Keep the live AppKit treemap outside the shader. It can lay out at its final
/// size while the outgoing SwiftUI overview is still covering it.
struct DialTransition: ViewModifier, Animatable {
    nonisolated static let library: ShaderLibrary? = {
        let url = Bundle.main.url(forResource: "DialTransition", withExtension: "metallib")
            ?? Bundle.module.url(forResource: "DialTransition", withExtension: "metallib")
        return url.map { ShaderLibrary(url: $0) }
    }()

    nonisolated static func shader(anchor: CGPoint, phase: Double) -> Shader {
        (library ?? .default).dialTransition(.boundingRect, .float2(anchor), .float(phase))
    }

    static func prepare() async {
        guard #available(macOS 15, *), library != nil else { return }
        try? await shader(anchor: .zero, phase: 0).compile(as: .layerEffect)
    }

    let sidebarWidth: CGFloat
    var phase: Double

    nonisolated var animatableData: Double {
        get { phase }
        set { phase = newValue }
    }

    func body(content: Content) -> some View {
        content.drawingGroup(opaque: true).visualEffect { view, proxy in
            let size = proxy.size
            let layout = WelcomeLayout(size: CGSize(width: size.width - sidebarWidth, height: size.height))
            let anchor = CGPoint(x: (sidebarWidth + layout.center.x) / max(size.width, 1),
                                 y: layout.center.y / max(size.height, 1))
            let shader = Self.shader(anchor: anchor, phase: phase)
            return view.layerEffect(shader, maxSampleOffset: .zero, isEnabled: phase > 0)
        }
    }
}
