import AppKit
import ImageIO
import SwiftUI

struct AtlasBackdrop: View {
    enum Scene: String, CaseIterable, Sendable {
        case launch = "Launch"
        case collection = "StarGathering"
        case preview = "Starlens"
        case picker = "Wayfinder"
        case scanning = "SkySurvey"
        case map = "StarChart"
        case trends = "Moonrise"
        case access = "NightGate"
    }

    let scene: Scene
    let emphasis: Double
    @State private var painting: CGImage?

    // Keep only a few decoded scenes around as the user moves between panels.
    private static let cache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()

    static func preload() {
        Task.detached(priority: .utility) { _ = Self.sky }
    }

    nonisolated static let sky = decode(name: "StarryNight", extension: "png")

    nonisolated static func image(for scene: Scene) -> CGImage? {
        decode(name: scene.rawValue, extension: "jpg", directory: "Scenes")
    }

    nonisolated private static func decode(name: String, extension ext: String, directory: String? = nil) -> CGImage? {
        let bundle = Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main : Bundle.module
        let url = bundle.url(forResource: name, withExtension: ext, subdirectory: directory)
        guard let url,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        // Pre-decode into an uncompressed premultiplied bitmap once so repaints never re-decode the artwork.
        let width = decoded.width
        let height = decoded.height
        let colorSpace = decoded.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: colorSpace,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else {
            return decoded
        }
        ctx.draw(decoded, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage() ?? decoded
    }

    var body: some View {
        Rectangle()
            .fill(AtlasColor.canvas)
            .overlay {
                if let painting {
                    Image(decorative: painting, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .opacity(emphasis)
                }
            }
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: scene) {
                let key = scene.rawValue as NSString
                painting = Self.cache.object(forKey: key)
                guard painting == nil else { return }
                let decoded = await Task.detached(priority: .userInitiated) { [scene] in
                    Self.image(for: scene)
                }.value
                guard !Task.isCancelled, let decoded else { return }
                Self.cache.setObject(decoded, forKey: key, cost: decoded.bytesPerRow * decoded.height)
                painting = decoded
            }
    }
}

/// A small, fixed dither shared by the window and Core Animation surfaces.
/// Drawn once at pixel resolution, so it stays still when the mouse moves.
struct AtlasGrain: View {
    nonisolated static let bitmap: CGImage? = {
        let side = 384
        var seed: UInt64 = 381
        var pixels = [UInt8]()
        pixels.reserveCapacity(side * side * 4)
        for _ in 0..<(side * side) {
            seed = 6364136223846793005 &* seed &+ 1
            let opacity = UInt8((seed >> 56) & 31)
            let ink: UInt8 = seed & (1 << 55) == 0 ? opacity : 0
            pixels.append(contentsOf: [ink, ink, ink, opacity])
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: .init(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }()

    var body: some View {
        if let image = Self.bitmap {
            Rectangle()
                .fill(ImagePaint(image: Image(decorative: image, scale: 2)))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// Both columns extend behind the title bar. Reserve the traffic lights once.
extension View {
    func atlasHeader() -> some View {
        frame(height: 60).padding(.top, 24)
    }
}

struct AtlasLogo: View {
    var body: some View {
        Text(verbatim: "SA")
            .font(.custom("TimesNewRomanPS-BoldMT", size: 24))
            .tracking(-1)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .foregroundStyle(AtlasColor.sunlight)
            .accessibilityHidden(true)
    }
}

struct AtlasMark: View {
    var body: some View {
        Canvas { context, size in
            let side = min(size.width, size.height)
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            func point(_ x: Double, _ y: Double) -> CGPoint {
                CGPoint(x: center.x + x * side, y: center.y + y * side)
            }

            let ring = CGRect(x: center.x - side * 0.39, y: center.y - side * 0.39,
                              width: side * 0.78, height: side * 0.78)
            let stroke = max(0.8, side / 82)
            var outline = context
            outline.opacity = 0.62
            outline.stroke(Path(ellipseIn: ring), with: .foreground, lineWidth: stroke)

            let north = Path { path in
                path.move(to: point(0, -0.48))
                path.addLine(to: point(0.13, 0.03))
                path.addLine(to: point(0, 0.14))
                path.addLine(to: point(-0.13, 0.03))
                path.closeSubpath()
            }
            let south = Path { path in
                path.move(to: point(-0.11, 0.15))
                path.addLine(to: point(0, 0.43))
                path.addLine(to: point(0.11, 0.15))
            }
            context.fill(north, with: .foreground)
            outline.stroke(south, with: .foreground, style: StrokeStyle(lineWidth: stroke, lineCap: .round))
        }
        .rotationEffect(.degrees(20))
        .accessibilityHidden(true)
    }
}

struct AtlasButtonStyle: ButtonStyle {
    var prominent = false
    var confirmed = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .foregroundStyle(prominent ? AtlasColor.canvas : AtlasColor.ivory)
            .background {
                if prominent {
                    let green = DialPalette.lightGreen
                    RoundedRectangle(cornerRadius: 9)
                        .fill(AtlasColor.sunlight)
                        .overlay {
                            RoundedRectangle(cornerRadius: 9)
                                .fill(LinearGradient(colors: [green.highlight, green.accent, green.shadow],
                                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                                .opacity(confirmed ? 1 : 0)
                        }
                        .shadow(color: (confirmed ? green.shadow : AtlasColor.amber).opacity(enabled ? 0.16 : 0),
                                radius: 8, y: 2)
                } else {
                    RoundedRectangle(cornerRadius: 9)
                        .fill(LinearGradient(colors: [.white.opacity(0.12), .white.opacity(0.06)],
                                             startPoint: .top, endPoint: .bottom))
                }
                AtlasGrain().opacity(0.42).clipShape(RoundedRectangle(cornerRadius: 9))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(focused ? (prominent ? AtlasColor.ivory : AtlasColor.gold) : .white.opacity(prominent ? 0 : 0.16),
                                  lineWidth: focused ? 2 : 1)
            }
            .overlay {
                if enabled {
                    ButtonHighlight()
                }
            }
            .opacity(enabled ? (configuration.isPressed ? 0.78 : 1) : 0.38)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private struct ButtonHighlight: View {
    @State private var hovered = false

    var body: some View {
        RoundedRectangle(cornerRadius: 9)
            .fill(.white.opacity(hovered ? 0.1 : 0))
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
            .accessibilityHidden(true)
    }
}
