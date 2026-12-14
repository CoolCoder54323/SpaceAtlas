import SwiftUI

struct MapTileLabel: View {
    let name: String
    let sizeLabel: String
    let icon: FileGlyph.Source
    let tileSize: CGSize
    let waiting: Bool

    var body: some View {
        let roomy = tileSize.width >= 170 && tileSize.height >= 145
        if tileSize.width >= 76 && tileSize.height >= 32 {
            VStack(spacing: roomy ? 6 : 4) {
                if tileSize.width >= 147 && tileSize.height >= 99 {
                    FileGlyph(source: icon, size: roomy ? 42 : 24)
                        .padding(.bottom, roomy ? 3 : 0)
                        .opacity(waiting ? 0.62 : 1)
                        .transition(.opacity)
                }
                Text(name)
                    .font(.system(size: roomy ? 16 : 12, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .lineLimit(roomy ? 2 : 1)
                if tileSize.height >= 56 {
                    Text(sizeLabel)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(AtlasColor.ivory.opacity(0.76))
                        .lineLimit(1)
                        .contentTransition(.numericText())
                }
            }
            .padding(roomy ? 12 : 8)
        }
    }
}
