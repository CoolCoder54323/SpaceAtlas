import QuickLookUI
import SwiftUI

struct FilePreview: View {
    let item: PreviewItem
    let model: AtlasModel
    @Environment(\.dismiss) private var dismiss
    @State private var quickLook: Bool
    @State private var content = Content.loading
    @State private var copied = false

    private enum Content {
        case loading, unavailable, details(FileDetails), quickLook, folder(FolderPeekListing)

        var available: Bool {
            switch self {
            case .details, .quickLook, .folder: true
            case .loading, .unavailable: false
            }
        }
    }

    init(item: PreviewItem, model: AtlasModel) {
        self.item = item
        self.model = model
        _quickLook = State(initialValue: item.prefersQuickLook)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(AtlasColor.stroke)
            Group {
                switch content {
                case .unavailable:
                    ContentUnavailableView(item.isDirectory ? "Folder unavailable" : "File unavailable",
                        systemImage: item.isDirectory ? "folder.badge.questionmark" : "doc.badge.ellipsis",
                        description: Text(item.isDirectory ? "This folder’s contents couldn’t be read."
                            : "This file moved or changed. Rescan the folder to update the listing."))
                case .quickLook:
                    QuickLookContent(url: item.url)
                case .details(let details):
                    FileDetailsView(item: item, details: details) { quickLook = true }
                case .folder(let listing):
                    FolderPreviewContents(listing: listing, item: item, model: model)
                case .loading:
                    ProgressView(item.isDirectory ? "Reading folder contents…" : "Reading file details…")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(AtlasColor.canvas.opacity(0.38))
            Divider().overlay(AtlasColor.stroke)
            actions
        }
        .frame(width: 820, height: 596)
        .foregroundStyle(AtlasColor.ivory)
        .background { AtlasBackdrop(scene: .preview, emphasis: 0.48) }
        .preferredColorScheme(.dark)
        .task(id: quickLook) {
            // Recheck identity before handing a path to Quick Look, even after a tab switch.
            content = .loading
            if item.isDirectory {
                let listing = await item.loadFolderContents(in: model)
                guard !Task.isCancelled else { return }
                content = listing.map(Content.folder) ?? .unavailable
                return
            }
            let loaded = await item.loadDetails()
            guard !Task.isCancelled else { return }
            if let loaded {
                content = quickLook ? .quickLook : .details(loaded)
            } else {
                content = .unavailable
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            FileGlyph(source: .type(item.type), size: 52)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: item.url.lastPathComponent)
                    .font(.system(size: 16, weight: .semibold))
                    .lineLimit(2).truncationMode(.middle)
                    .accessibilityAddTraits(.isHeader)
                Text(verbatim: item.url.deletingLastPathComponent().path)
                    .font(.system(size: 12))
                    .foregroundStyle(AtlasColor.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            .textSelection(.enabled)
            .help(item.url.path)
            Spacer(minLength: 4)
            Button("Done") { dismiss() }
                .buttonStyle(AtlasButtonStyle())
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
    }

    private var actions: some View {
        HStack(spacing: 10) {
            if !item.isDirectory {
                Picker("File view", selection: $quickLook) {
                    Text("Details").tag(false)
                    Text("Quick Look").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 186)
            }
            Spacer()
            Button {
                NSPasteboard.general.clearContents()
                copied = NSPasteboard.general.setString(item.url.path, forType: .string)
            } label: {
                Label(copied ? "Copied" : "Copy Path", systemImage: copied ? "checkmark" : "doc.on.doc")
            }
            .buttonStyle(AtlasButtonStyle())
            .keyboardShortcut("c", modifiers: [.command, .option])
            .task(id: copied) {
                guard copied else { return }
                try? await Task.sleep(for: .seconds(1.5))
                copied = false
            }
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
            } label: {
                Label("Reveal in Finder", systemImage: "magnifyingglass")
            }
            .buttonStyle(AtlasButtonStyle())
            let candidate = item.candidate(in: model)
            let collected = candidate.map(model.isCollected) ?? false
            Button {
                guard item.candidate(in: model) != nil else { return }
                model.stage(item.index)
            } label: {
                Label(collected ? "Collected" : "Collect", systemImage: collected ? "checkmark" : "tray.and.arrow.down")
            }
            .buttonStyle(AtlasButtonStyle(prominent: !collected))
            .disabled(candidate == nil || collected || model.movingItems)
            .help(candidate == nil ? "A current, verified scan is required to collect this item" : "Add to Collection for review")
        }
        .disabled(!content.available)
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
    }
}

private struct FolderPreviewContents: View {
    let listing: FolderPeekListing
    let item: PreviewItem
    let model: AtlasModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Folder contents").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Text(formatBytes(item.countedBytes) + (item.metric == .disk ? " on disk" : " file size"))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(AtlasColor.gold)
            }
            if listing.orderedIndices.isEmpty {
                ContentUnavailableView("Empty folder", systemImage: "folder")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(listing.orderedIndices.prefix(PreviewItem.folderPreviewLimit)), id: \.self) { index in
                            let node = listing.scan.nodes[index]
                            let url = listing.scan.url(for: index)
                            HStack(spacing: 10) {
                                FileGlyph(source: FileAppearance(node, url: url).icon, size: 24)
                                Text(verbatim: node.name).lineLimit(1).truncationMode(.middle).help(node.name)
                                Spacer()
                                if let size = model.previewSize(for: node, at: url, metric: item.metric) {
                                    Text(size).monospacedDigit().foregroundStyle(AtlasColor.secondary)
                                }
                            }
                            .padding(.vertical, 6)
                            .accessibilityElement(children: .combine)
                            Divider().overlay(AtlasColor.stroke)
                        }
                    }
                }
                if listing.orderedIndices.count > PreviewItem.folderPreviewLimit {
                    Text("Showing \(PreviewItem.folderPreviewLimit) items. More items are in this folder.")
                        .font(.caption)
                        .foregroundStyle(AtlasColor.secondary)
                }
            }
        }
        .padding(22)
    }
}

private struct QuickLookContent: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal)!
        // Switching tabs also dismantles the view. Give it a single close path.
        view.shouldCloseWithWindow = false
        view.autostarts = true
        view.previewItem = url as NSURL
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {}

    static func dismantleNSView(_ view: QLPreviewView, coordinator: ()) {
        view.close()
    }
}
