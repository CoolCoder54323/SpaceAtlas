import AtlasCore
import SwiftUI

/// Highlights the results of the finished scan.
struct TourReport: View {
    let summary: TourSummary
    let openPractice: () -> Void
    let finish: () -> Void

    var body: some View {
        ZStack {
            AtlasColor.canvas.opacity(0.77)
            VStack(alignment: .leading, spacing: 0) {
                ScanHighlights(summary: summary)
                Spacer(minLength: 0)
                controls
            }
            .padding(36)
            .frame(width: 780, height: 510, alignment: .topLeading)
            .background {
                AtlasBackdrop(scene: .trends, emphasis: 0.94)
                LinearGradient(stops: [
                    .init(color: AtlasColor.canvas.opacity(0.48), location: 0),
                    .init(color: AtlasColor.canvas.opacity(0.75), location: 0.53),
                    .init(color: .clear, location: 0.80)
                ], startPoint: .leading, endPoint: .trailing)
            }
            .clipShape(RoundedRectangle(cornerRadius: 24))
            .overlay {
                RoundedRectangle(cornerRadius: 24)
                    .strokeBorder(LinearGradient(colors: [AtlasColor.gold.opacity(0.6), AtlasColor.stroke],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            .shadow(color: .black.opacity(0.38), radius: 30, y: 12)
        }
        .foregroundStyle(AtlasColor.ivory)
        .accessibilityAddTraits(.isModal)
        .accessibilityIdentifier("tourReport")
        .onExitCommand(perform: finish)
    }

    private var controls: some View {
        HStack(spacing: 14) {
            Button("Skip practice", action: finish)
                .buttonStyle(AtlasButtonStyle())
            Spacer()
            Button("Open practice folder", action: openPractice)
                .buttonStyle(AtlasButtonStyle(prominent: true))
                .keyboardShortcut(.defaultAction)
        }
    }
}

private struct ScanHighlights: View {
    let summary: TourSummary
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revealed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Label {
                Text(verbatim: summary.title)
                    .lineLimit(1).truncationMode(.middle)
            } icon: {
                Image(systemName: "checkmark.circle.fill")
            }
            .foregroundStyle(AtlasColor.gold)
            .font(.system(size: 14, weight: .medium))
            .frame(maxWidth: 420, alignment: .leading)

            Text("Here’s where it went.")
                .font(.system(size: 42, design: .serif)).tracking(-1.2)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 8)

            HStack(spacing: 36) {
                statistic(formatBytes(summary.bytes), label: "On disk")
                statistic(summary.files.formatted(), label: "Files")
                statistic(summary.folders.formatted(), label: "Folders")
            }
            .padding(.vertical, 24)

            HStack(alignment: .top, spacing: 24) {
                topLevelItems
                if !summary.largestFiles.isEmpty {
                    largestFiles
                }
            }

            if summary.skipped > 0 {
                Label("\(summary.skipped.formatted()) skipped. Totals include only measured items.",
                      systemImage: "exclamationmark.circle")
                    .foregroundStyle(AtlasColor.gold)
                    .font(.system(size: 12))
                    .padding(.top, 14)
            }
        }
        .onAppear { revealed = true }
    }

    private var topLevelItems: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Largest items at the top level")
                .font(.system(size: 15, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            if summary.leaders.isEmpty {
                Text("No top-level items used space on disk.")
                    .foregroundStyle(AtlasColor.secondary)
            } else {
                ForEach(summary.leaders.indices, id: \.self) { index in
                    leader(index)
                }
            }
        }
        .frame(maxWidth: 410, alignment: .leading)
    }

    private var largestFiles: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Largest files")
                .font(.system(size: 15, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            ForEach(summary.largestFiles.indices, id: \.self) { index in
                let file = summary.largestFiles[index]
                HStack(spacing: 8) {
                    Image(systemName: "doc")
                        .foregroundStyle(AtlasColor.secondary)
                        .accessibilityHidden(true)
                    Text(verbatim: file.name)
                        .lineLimit(1).truncationMode(.middle).help(file.name)
                    Spacer(minLength: 8)
                    Text(formatBytes(file.bytes))
                        .monospacedDigit().foregroundStyle(AtlasColor.gold).fixedSize()
                }
                .font(.system(size: 13, weight: .medium))
                .accessibilityElement(children: .combine)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AtlasColor.canvas.opacity(0.82), in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(AtlasColor.stroke) }
    }

    private func statistic(_ value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value)
                .font(.system(size: 28, weight: .medium, design: .serif))
                .foregroundStyle(AtlasColor.sunlight)
                .lineLimit(1).minimumScaleFactor(0.64)
            Text(label)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(AtlasColor.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func leader(_ index: Int) -> some View {
        let item = summary.leaders[index]
        let share = min(1, Double(item.bytes) / Double(max(1, summary.bytes)))
        return VStack(spacing: 6) {
            HStack {
                Text(verbatim: item.name).lineLimit(1).truncationMode(.middle).help(item.name)
                Spacer()
                Text(formatBytes(item.bytes)).monospacedDigit().fixedSize()
                Text(share < 0.005 ? "<1%" : share.formatted(.percent.precision(.fractionLength(0))))
                    .foregroundStyle(AtlasColor.secondary)
                    .monospacedDigit().frame(width: 48, alignment: .trailing)
            }
            .font(.system(size: 13, weight: .medium))
            Capsule().fill(AtlasColor.stroke)
                .overlay {
                    Capsule().fill(AtlasColor.sunlight)
                        .scaleEffect(x: revealed || reduceMotion ? share : 0, anchor: .leading)
                        .animation(reduceMotion ? nil : .smooth(duration: 0.75).delay(Double(index) * 0.12),
                                   value: revealed)
                }
                .frame(height: 5)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }
}
