import SwiftUI

extension View {
    func trendGlass(radius: CGFloat = 18, accent: Color = AtlasColor.secondary,
                    highlighted: Bool = false, subdued: Bool = false, elevated: Bool = false) -> some View {
        background(TrendsSurface(radius: radius, accent: accent, highlighted: highlighted,
                                subdued: subdued, elevated: elevated))
    }
}

private struct TrendsSurface: View {
    let radius: CGFloat
    let accent: Color
    let highlighted: Bool
    var subdued = false
    var elevated = false
    @Environment(\.accessibilityReduceTransparency) private var solid

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let quiet = subdued && !highlighted
        let colors: [Color] = quiet
            ? [Color(rgb: 0x0B1526), Color(rgb: 0x060D19)]
            : elevated && !highlighted
                ? [Color(rgb: 0x20375A), Color(rgb: 0x101F39)]
                : [Color(rgb: 0x172B49), Color(rgb: 0x0B172E)]
        let fillOpacity = solid ? 1 : (quiet ? 0.88 : elevated ? 0.94 : 0.91)
        let washOpacity = highlighted ? 0.21 : quiet ? 0.025 : elevated ? 0.11 : 0.085
        let topBorderOpacity = highlighted ? 1.0 : quiet ? 0.14 : elevated ? 0.56 : 0.46
        let midBorderOpacity = highlighted ? 0.40 : quiet ? 0.06 : elevated ? 0.27 : 0.10
        let endBorderOpacity = highlighted ? 0.75 : quiet ? 0.08 : elevated ? 0.38 : 0.20

        shape.fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            .opacity(fillOpacity)
            .shadow(color: .black.opacity(quiet ? 0.20 : elevated ? 0.42 : 0.32),
                    radius: elevated ? 13 : 12, y: elevated ? 6 : 7)
            .overlay {
                shape.fill(LinearGradient(colors: [accent.opacity(washOpacity), .clear, .clear],
                                          startPoint: .topLeading, endPoint: .bottomTrailing))
                AtlasGrain().opacity(quiet ? 0.22 : 0.43).clipShape(shape)
                shape.strokeBorder(LinearGradient(colors: [quiet ? .white.opacity(topBorderOpacity) : accent.opacity(topBorderOpacity),
                                                             .white.opacity(midBorderOpacity),
                                                             quiet ? .white.opacity(endBorderOpacity) : accent.opacity(endBorderOpacity)],
                                                  startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct TrendsTileStyle: ButtonStyle {
    var tint = AtlasColor.gold
    var radius: CGFloat = 15
    var subdued = false
    var elevated = false
    @State private var hovered = false
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let lit = (hovered || focused) && enabled
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        configuration.label
            .clipShape(shape)
            .trendGlass(radius: radius, accent: tint, highlighted: lit, subdued: subdued, elevated: elevated)
            .contentShape(shape)
            .overlay {
                if focused && enabled {
                    shape.strokeBorder(AtlasColor.ivory, lineWidth: 2)
                        .allowsHitTesting(false)
                }
            }
            .shadow(color: tint.opacity(lit ? 0.16 : 0), radius: 10)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.975 : 1)
            .offset(y: lit && !reduceMotion ? -3 : 0)
            .opacity(enabled ? 1 : 0.55)
            .onHover { hovered = $0 }
            .animation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.2), value: lit)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

struct TrendsTitle: View {
    let lead: String
    let emphasis: String
    let size: CGFloat

    var body: some View {
        HStack(spacing: size * 0.19) {
            Text(lead)
            Text(emphasis).italic().foregroundStyle(AtlasColor.sunlight)
        }
        .font(.system(size: size, design: .serif))
        .tracking(-size * 0.045)
        .lineLimit(1)
        .minimumScaleFactor(0.61)
        .shadow(color: .black.opacity(0.7), radius: 6, y: 2)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}
