import Foundation

public struct TrashItem: Identifiable, Sendable {
    public let id: URL
    public let name: String
    public let kind: ItemKind
    public let allocated: Int64
    private let identity: FileIdentity

    public init?(scan: ScanResult, index: Int) {
        let item = scan.nodes[index]
        guard item.parent != nil, !item.incomplete, let identity = item.identity else { return nil }
        let url = scan.url(for: index).standardizedFileURL
        let path = url.path
        let dataPrefix = "/System/Volumes/Data"
        let logicalPath = path.hasPrefix(dataPrefix + "/") ? String(path.dropFirst(dataPrefix.count)) : path
        // Block only the root-level protected paths themselves, not everything beneath them.
        // e.g. /Users is protected but /Users/example/Downloads is fine.
        let protectedExact = ["/System", "/Library", "/Applications", "/Users", "/private", "/Volumes",
                               "/bin", "/sbin", "/usr", "/dev"]
        let homeDir = FileManager.default.homeDirectoryForCurrentUser.path
        guard !protectedExact.contains(logicalPath),
              !logicalPath.hasPrefix("/System/"),
              logicalPath != homeDir,
              !url.pathComponents.contains(".Trash"),
              !url.pathComponents.contains(".Trashes") else { return nil }
        id = url
        name = item.name
        kind = item.kind
        allocated = item.allocated
        self.identity = identity
    }

    public func isValid() -> Bool {
        let parent = id.deletingLastPathComponent()
        return parent.resolvingSymlinksInPath().path == parent.path && identity.matches(id)
    }

    @discardableResult
    public func moveToTrash() throws -> URL? {
        guard isValid() else { throw CocoaError(.fileWriteFileExists, userInfo: [
            NSLocalizedDescriptionKey: "This item changed since the scan. Remove it from the collection, then scan again."
        ]) }
        var trashedURL: NSURL?
        try FileManager.default.trashItem(at: id, resultingItemURL: &trashedURL)
        return trashedURL as URL?
    }

    public func contains(_ item: TrashItem) -> Bool {
        item.id.path.hasPrefix(id.path + "/")
    }
}
