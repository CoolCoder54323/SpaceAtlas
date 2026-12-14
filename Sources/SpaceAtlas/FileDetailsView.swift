import SwiftUI

struct FileDetailsView: View {
    let item: PreviewItem
    let details: FileDetails
    let showQuickLook: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: showQuickLook) {
                FileThumbnail(url: item.url, identity: item.identity, icon: .type(item.type), style: .preview)
                    .shadow(color: .black.opacity(0.32), radius: 8, y: 4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open in Quick Look")
            .help("Open in Quick Look")
            .frame(width: 380)
            .padding(.horizontal, 20)
            .frame(maxHeight: .infinity)
            .background(AtlasColor.canvas)
            Divider().overlay(AtlasColor.stroke)
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 16) {
                    size(.disk, bytes: details.allocated)
                    size(.logical, bytes: details.logical)
                }
                Divider().overlay(AtlasColor.stroke)
                row("Kind", value: item.kind)
                row("Opens with", value: details.application ?? "No default app")
                row("Created", value: details.created.formatted(date: .abbreviated, time: .shortened))
                row("Modified", value: details.modified.formatted(date: .abbreviated, time: .shortened))
                Divider().overlay(AtlasColor.stroke)
                storage
            }
            .padding(.horizontal, 26)
            .textSelection(.enabled)
        }
    }

    @ViewBuilder private var storage: some View {
        let actualBytes = item.metric == .disk ? details.allocated : details.logical
        let countedElsewhere = details.hasMultipleLinks && item.countedBytes == 0 && actualBytes > 0
        if let share = item.share, let total = item.folderBytes, !countedElsewhere {
            let percent = share > 0 && share < 0.001 ? "<0.1%" : share.formatted(.percent.precision(.fractionLength(0...1)))
            HStack(spacing: 12) {
                ZStack {
                    Circle().stroke(AtlasColor.stroke, lineWidth: 4)
                    Circle().trim(from: 0, to: share)
                        .stroke(AtlasColor.sunlight, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Image(systemName: "folder").foregroundStyle(AtlasColor.gold)
                }
                .frame(width: 40, height: 40)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: percent + " of " + item.url.deletingLastPathComponent().lastPathComponent)
                        .font(.system(size: 14, weight: .semibold))
                        .truncationMode(.middle)
                    Text(formatBytes(total) + (item.metric == .disk ? " on disk" : " total file size"))
                        .font(.system(size: 12))
                        .foregroundStyle(AtlasColor.secondary)
                }
                .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
        } else {
            Text(shareMessage(countedElsewhere: countedElsewhere))
                .font(.system(size: 12))
                .foregroundStyle(AtlasColor.secondary)
                .frame(minHeight: 40)
        }
    }

    private func shareMessage(countedElsewhere: Bool) -> String {
        guard let total = item.folderBytes else { return "Folder share unavailable for this scan" }
        if countedElsewhere { return "Storage counted under another hard link" }
        return total == 0 ? "No measured bytes in this folder" : "Folder share unavailable for this scan"
    }

    private func size(_ metric: SizeMetric, bytes: Int64) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(metric.rawValue)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(AtlasColor.secondary)
            Text(formatBytes(bytes))
                .font(.system(size: 26, weight: .medium, design: .rounded))
                .lineLimit(1).minimumScaleFactor(0.65)
                .foregroundStyle(metric == item.metric ? AtlasColor.gold : AtlasColor.ivory)
                .help("\(bytes.formatted()) bytes")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func row(_ label: String, value: String) -> some View {
        HStack(spacing: 12) {
            Text(label).foregroundStyle(AtlasColor.secondary)
            Spacer(minLength: 0)
            Text(verbatim: value)
                .fontWeight(.medium)
                .lineLimit(1).truncationMode(.middle)
                .help(value)
        }
        .font(.system(size: 13))
        .accessibilityElement(children: .combine)
    }
}
