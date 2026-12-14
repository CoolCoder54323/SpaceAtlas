import AppKit
import AtlasCore
import UniformTypeIdentifiers

struct PreviewItem: Identifiable, Sendable {
    static let folderPreviewLimit = 100
    let url: URL
    let identity: FileIdentity
    let index: Int
    let metric: SizeMetric
    let countedBytes: Int64
    let folderBytes: Int64?
    var isDirectory = false
    var id: URL { url }

    var share: Double? {
        guard let folderBytes, folderBytes > 0, countedBytes <= folderBytes else { return nil }
        return Double(countedBytes) / Double(folderBytes)
    }

    // A scan can finish or reorder the listing while the sheet is open.
    @MainActor
    func candidate(in model: AtlasModel) -> TrashItem? {
        guard let result = model.result, result.nodes.indices.contains(index),
              result.nodes[index].identity == identity, result.url(for: index) == url else { return nil }
        return model.candidate(index)
    }

    var type: UTType {
        if isDirectory { return .folder }
        return url.pathExtension.isEmpty ? .data : UTType(filenameExtension: url.pathExtension) ?? .data
    }

    var kind: String {
        let suffix = url.pathExtension
        if suffix.lowercased() == "wbfs" { return "Wii disc image" }
        if type != .data, let name = type.localizedDescription { return name }
        return suffix.isEmpty ? "File" : "\(suffix.uppercased()) file"
    }

    // Pages and images fit beside the metadata. Text and playback need the full viewer.
    var prefersQuickLook: Bool {
        type.conforms(to: .text) || type.conforms(to: .audiovisualContent)
    }

    @MainActor
    func loadFolderContents(in model: AtlasModel) async -> FolderPeekListing? {
        guard isDirectory, model.canPeek(at: url) else { return nil }
        return await FolderPeekRequest(url: url, identity: identity).load(previewLimit: Self.folderPreviewLimit + 1)
    }

    func loadDetails() async -> FileDetails? {
        await Task.detached(priority: .userInitiated) {
            guard let info = identity.matchingMetadata(at: url), info.st_mode & S_IFMT == S_IFREG else { return nil }
            let app = NSWorkspace.shared.urlForApplication(toOpen: url)
            return FileDetails(
                allocated: max(0, info.st_blocks) * 512, logical: max(0, info.st_size),
                hasMultipleLinks: info.st_nlink > 1,
                created: Date(timeIntervalSince1970: Double(info.st_birthtimespec.tv_sec)),
                modified: Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec)),
                application: app?.deletingPathExtension().lastPathComponent
            )
        }.value
    }
}

struct FileDetails: Sendable {
    let allocated: Int64
    let logical: Int64
    let hasMultipleLinks: Bool
    let created: Date
    let modified: Date
    let application: String?
}
