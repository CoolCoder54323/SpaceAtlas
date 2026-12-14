import Darwin
import Foundation

public enum ItemKind: String, Codable, Sendable {
    case directory, file, link, unavailable
}

public struct FileIdentity: Codable, Equatable, Sendable {
    let device: Int32
    let inode: UInt64
    let changedSeconds: Int
    let changedNanoseconds: Int

    init(_ metadata: stat) {
        self.init(device: metadata.st_dev, inode: metadata.st_ino, changed: metadata.st_ctimespec)
    }

    init(device: Int32, inode: UInt64, changed: timespec) {
        self.device = device
        self.inode = inode
        changedSeconds = changed.tv_sec
        changedNanoseconds = changed.tv_nsec
    }

    public func matches(_ url: URL) -> Bool {
        matchingMetadata(at: url) != nil
    }

    package func matchingMetadata(at url: URL) -> stat? {
        var metadata = stat()
        let status = url.withUnsafeFileSystemRepresentation { lstat($0!, &metadata) }
        return status == 0 && self == Self(metadata) ? metadata : nil
    }

    func identifiesDirectory(_ metadata: stat) -> Bool {
        metadata.st_mode & S_IFMT == S_IFDIR && metadata.st_dev == device && metadata.st_ino == inode
    }

    public func isSameFile(as other: Self) -> Bool {
        device == other.device && inode == other.inode
    }
}

public struct ScanNode: Codable, Sendable {
    public let name: String
    public let kind: ItemKind
    public let parent: Int?
    public let identity: FileIdentity?
    public internal(set) var allocated: Int64
    public internal(set) var logical: Int64
    public internal(set) var children: [Int] = []
    public internal(set) var incomplete = false
}

public struct ScanResult: Codable, Sendable {
    public let rootURL: URL
    public let nodes: [ScanNode]
    public let files: Int
    public let directories: Int
    public let skipped: Int
    public let duration: TimeInterval
    var usedBulkMetadata = false

    public func url(for index: Int) -> URL {
        if nodes[index].parent == 0 {
            let item = nodes[index]
            return rootURL.appending(path: item.name, directoryHint: item.kind == .directory ? .isDirectory : .notDirectory)
        }
        var pieces: [Int] = []
        var cursor = index
        while let parent = nodes[cursor].parent {
            pieces.append(cursor)
            cursor = parent
        }
        return pieces.reversed().reduce(rootURL) { url, index in
            let item = nodes[index]
            return url.appending(path: item.name, directoryHint: item.kind == .directory ? .isDirectory : .notDirectory)
        }
    }

    /// Keep the shallow listing visible while a depth-first walk discovers its siblings.
    public func includingUnmeasuredEntries(from listing: ScanResult) -> ScanResult {
        guard rootURL == listing.rootURL, nodes.count < listing.nodes.count else { return self }
        let names = Set(nodes.dropFirst().map(\.name))
        var merged = nodes
        for var item in listing.nodes.dropFirst() where !names.contains(item.name) {
            item.allocated = 0
            item.logical = 0
            merged[0].children.append(merged.count)
            merged.append(item)
        }
        return ScanResult(rootURL: rootURL, nodes: merged, files: files, directories: directories,
                          skipped: skipped, duration: duration, usedBulkMetadata: usedBulkMetadata)
    }
}

public struct ScanProgress: Sendable {
    // Limit UI progress updates for folder measurements, including counter-only rechecks.
    static let summaryInterval: TimeInterval = 1.0 / 8
    static let counterInterval: TimeInterval = 0.035

    public let entries: Int
    public let bytes: Int64
    /// Available during folder scans. Contains only the root and its direct children.
    public let snapshot: ScanResult?

    package init(entries: Int, bytes: Int64, snapshot: ScanResult? = nil) {
        self.entries = entries
        self.bytes = bytes
        self.snapshot = snapshot
    }

    static func folder(
        _ root: URL, nodes: [ScanNode], entries: Int, bytes: Int64, files: Int,
        directories: Int, skipped: Int, duration: TimeInterval
    ) -> Self {
        var snapshot = nodes
        snapshot[0].allocated = bytes
        snapshot[0].logical = nodes.dropFirst().reduce(0) { $0 + $1.logical }
        snapshot[0].incomplete = skipped > 0 || nodes[0].incomplete
        return Self(entries: entries, bytes: bytes,
                    snapshot: ScanResult(rootURL: root, nodes: snapshot, files: files, directories: directories,
                                         skipped: skipped, duration: duration))
    }
}

public enum ScanFailure: LocalizedError {
    case unavailable(Int32)
    case notDirectory
    case directoryChanged

    package var isPermissionDenied: Bool {
        if case .unavailable(let code) = self { return code == EACCES || code == EPERM }
        return false
    }

    public var errorDescription: String? {
        switch self {
        case .unavailable(let code): String(cString: strerror(code))
        case .notDirectory: "Choose a folder or a mounted volume to scan."
        case .directoryChanged: "This folder moved or was replaced. Refresh its parent folder to find it again."
        }
    }
}

public struct DiskScanner {
    enum ScanShape {
        case tree, summary, listing
    }

    struct LinkKey: Hashable {
        let device: Int32
        let inode: UInt64
    }

    public static func scan(
        _ url: URL,
        progress: @Sendable (ScanProgress) -> Void = { _ in }
    ) throws -> ScanResult {
        let started = Date()
        let (root, metadata) = try scanRoot(url)
        return try scanUsingFTS(root, metadata: metadata, started: started, progress: progress)
    }

    public static func scanConcurrently(
        _ url: URL,
        progress: @Sendable (ScanProgress) -> Void = { _ in }
    ) async throws -> ScanResult {
        try await scanConcurrently(url, expectedDirectory: nil, shape: .tree, shouldEnterFolder: nil, progress: progress).scan
    }

    /// Scan the chosen subtree and return only the entries needed for its map.
    public static func scanFolder(
        _ url: URL, expectedDirectory: FileIdentity? = nil,
        progress: @Sendable (ScanProgress) -> Void = { _ in }
    ) async throws -> ScanResult {
        try await scanFolder(url, expectedDirectory: expectedDirectory, shouldEnterFolder: nil, progress: progress)
    }

    package static func scanFolder(
        _ url: URL, expectedDirectory: FileIdentity? = nil,
        shouldEnterFolder: (@Sendable (String) -> Bool)?,
        onAccessDenied: (@Sendable (String) -> Void)? = nil,
        includeProgressSnapshots: Bool = true,
        onFallbackListing: (@Sendable (ScanResult) async -> Void)? = nil,
        progress: @Sendable (ScanProgress) -> Void = { _ in }
    ) async throws -> ScanResult {
        try await scanConcurrently(url, expectedDirectory: expectedDirectory, shape: .summary,
                                   shouldEnterFolder: shouldEnterFolder, onAccessDenied: onAccessDenied,
                                   includeProgressSnapshots: includeProgressSnapshots,
                                   onFallbackListing: onFallbackListing, progress: progress).scan
    }

    package static func measureFolder(
        _ url: URL, expectedDirectory: FileIdentity? = nil,
        shouldEnterFolder: (@Sendable (String) -> Bool)? = nil,
        onAccessDenied: (@Sendable (String) -> Void)? = nil,
        includeProgressSnapshots: Bool = true,
        onFallbackListing: (@Sendable (ScanResult) async -> Void)? = nil,
        captureLargestFiles: Bool = false,
        checkpoint: (@Sendable (ScanProgress) async throws -> Void)? = nil,
        progress: @Sendable (ScanProgress) -> Void = { _ in }
    ) async throws -> (scan: ScanResult, index: FolderSizeIndex?) {
        try await scanConcurrently(url, expectedDirectory: expectedDirectory, shape: .summary, buildIndex: true,
                                   shouldEnterFolder: shouldEnterFolder, onAccessDenied: onAccessDenied,
                                   includeProgressSnapshots: includeProgressSnapshots,
                                   onFallbackListing: onFallbackListing, captureLargestFiles: captureLargestFiles,
                                   checkpoint: checkpoint, progress: progress)
    }

    /// List immediate entries while recursive sizes are being calculated.
    public static func listFolder(_ url: URL, expectedDirectory: FileIdentity? = nil) throws -> ScanResult {
        let started = Date()
        let (root, metadata) = try scanRoot(url, expectedDirectory: expectedDirectory)
        return try listDirectory(root, metadata: metadata, started: started)
    }

    /// Read a small, shallow sample for an interactive folder preview.
    public static func previewFolder(_ url: URL, expectedDirectory: FileIdentity, limit: Int = 32) throws -> ScanResult {
        guard !MediaLibraryPolicy.contains(url) else { throw ScanFailure.unavailable(EACCES) }
        let (root, metadata) = try scanRoot(url, expectedDirectory: expectedDirectory)
        guard !MediaLibraryPolicy.contains(root) else { throw ScanFailure.unavailable(EACCES) }
        return try listDirectory(root, metadata: metadata, started: .now, limit: max(1, limit))
    }

    static func listDirectory(_ root: URL, metadata: stat, started: Date = .now, limit: Int? = nil) throws -> ScanResult {
        if BulkScanner.supports(root) {
            do {
                return try BulkScanner.listDirectory(root, metadata: metadata, started: started, limit: limit)
            } catch BulkScanner.Failure.unsupported {
                // Fall back to fts when the volume or entry omits required bulk attributes (e.g., firmlinks).
            }
        }
        return try scanUsingFTS(root, metadata: metadata, started: started, shape: .listing,
                                listingLimit: limit, progress: { _ in })
    }

    private static func scanConcurrently(
        _ url: URL, expectedDirectory: FileIdentity?, shape: ScanShape, buildIndex: Bool = false,
        shouldEnterFolder: (@Sendable (String) -> Bool)?,
        onAccessDenied: (@Sendable (String) -> Void)? = nil,
        includeProgressSnapshots: Bool = true,
        onFallbackListing: (@Sendable (ScanResult) async -> Void)? = nil,
        captureLargestFiles: Bool = false,
        checkpoint: (@Sendable (ScanProgress) async throws -> Void)? = nil,
        progress: @Sendable (ScanProgress) -> Void
    ) async throws -> (scan: ScanResult, index: FolderSizeIndex?) {
        let started = Date()
        let (root, metadata) = try scanRoot(url, expectedDirectory: expectedDirectory)
        var result: ScanResult?
        var index = buildIndex ? FolderSizeIndex.Builder(captureLargestFiles: captureLargestFiles) : nil
        if BulkScanner.supports(root) {
            do {
                result = try await BulkScanner.scan(root, metadata: metadata, started: started,
                                                    summarize: shape == .summary, shouldEnterFolder: shouldEnterFolder,
                                                    onAccessDenied: onAccessDenied,
                                                    includeProgressSnapshots: includeProgressSnapshots,
                                                    directoryIndex: index, checkpoint: checkpoint, progress: progress)
            } catch BulkScanner.Failure.unsupported {
                // Filesystems can omit required attributes for individual entries.
                if buildIndex { index = FolderSizeIndex.Builder(captureLargestFiles: captureLargestFiles) }
            }
        }
        if result == nil, let onFallbackListing,
           let listing = try? scanUsingFTS(root, metadata: metadata, started: started, shape: .listing, progress: { _ in }) {
            await onFallbackListing(listing)
        }
        try Task.checkCancellation()
        let scan: ScanResult
        if let result {
            scan = result
        } else {
            var walk = try FTSWalk(root, metadata: metadata, started: started, shape: shape,
                                   shouldEnterFolder: shouldEnterFolder, onAccessDenied: onAccessDenied,
                                   includeProgressSnapshots: includeProgressSnapshots, directoryIndex: index)
            while let update = try walk.nextBatch() {
                progress(update)
                try await checkpoint?(update)
            }
            scan = try walk.finish()
        }
        if shape == .summary {
            let checkedURL = expectedDirectory == nil ? root : url
            _ = try scanRoot(checkedURL, expectedDirectory: FileIdentity(metadata))
        }
        return (scan, try index?.finish())
    }

    static func scanRoot(_ url: URL, expectedDirectory: FileIdentity? = nil) throws -> (URL, stat) {
        let requested = url.standardizedFileURL
        let root = requested.resolvingSymlinksInPath()
        var rootMetadata = stat()
        let rootStatus = root.withUnsafeFileSystemRepresentation { lstat($0!, &rootMetadata) }
        guard rootStatus == 0 else { throw ScanFailure.unavailable(errno) }
        guard rootMetadata.st_mode & S_IFMT == S_IFDIR else { throw ScanFailure.notDirectory }
        if let expectedDirectory {
            guard expectedDirectory.identifiesDirectory(rootMetadata) else { throw ScanFailure.directoryChanged }
            if root.path != url.path {
                // Foundation also rewrites APFS Data paths through system firmlinks.
                // POSIX realpath keeps those paths and resolves symbolic links.
                guard let physicalPath = url.withUnsafeFileSystemRepresentation({ path in
                    path.flatMap { realpath($0, nil) }
                }) else { throw ScanFailure.directoryChanged }
                defer { free(physicalPath) }
                guard String(validatingCString: physicalPath) == url.path else { throw ScanFailure.directoryChanged }
            }
        }

        return (root, rootMetadata)
    }

    static func scanUsingFTS(
        _ root: URL, metadata rootMetadata: stat, started: Date,
        shape: ScanShape = .tree, listingLimit: Int? = nil,
        shouldEnterFolder: (@Sendable (String) -> Bool)? = nil,
        onAccessDenied: (@Sendable (String) -> Void)? = nil,
        includeProgressSnapshots: Bool = true,
        directoryIndex: FolderSizeIndex.Builder? = nil,
        progress: @Sendable (ScanProgress) -> Void
    ) throws -> ScanResult {
        var walk = try FTSWalk(root, metadata: rootMetadata, started: started, shape: shape, listingLimit: listingLimit,
                               shouldEnterFolder: shouldEnterFolder, onAccessDenied: onAccessDenied,
                               includeProgressSnapshots: includeProgressSnapshots, directoryIndex: directoryIndex)
        while let update = try walk.nextBatch() { progress(update) }
        return try walk.finish()
    }

    // Both entry points consume the same batches. The asynchronous walker can
    // suspend between them without blocking a thread or restarting enumeration.
    private struct FTSWalk: ~Copyable {
        let root: URL
        let rootMetadata: stat
        let started: Date
        let shape: ScanShape
        let listingLimit: Int?
        let shouldEnterFolder: (@Sendable (String) -> Bool)?
        let onAccessDenied: (@Sendable (String) -> Void)?
        let includeProgressSnapshots: Bool
        let directoryIndex: FolderSizeIndex.Builder?
        let path: UnsafeMutablePointer<CChar>
        let tree: UnsafeMutablePointer<FTS>

        var nodes: [ScanNode] = []
        var ancestors: [(index: Int, name: String?, identified: Bool, directory: Int?)] = []
        var countedLinks: Set<LinkKey> = []
        var files = 0
        var directories = 0
        var skipped = 0
        var entries = 0
        var observedBytes: Int64 = 0
        var lastProgress: Date
        var reportedContents = false

        init(_ root: URL, metadata: stat, started: Date, shape: ScanShape, listingLimit: Int? = nil,
             shouldEnterFolder: (@Sendable (String) -> Bool)?, onAccessDenied: (@Sendable (String) -> Void)?,
             includeProgressSnapshots: Bool, directoryIndex: FolderSizeIndex.Builder?) throws {
            guard let path = root.withUnsafeFileSystemRepresentation({ strdup($0!) }) else {
                throw ScanFailure.unavailable(ENOMEM)
            }
            guard let tree = fts_open([path, nil], FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else {
                let failure = ScanFailure.unavailable(errno)
                free(path)
                throw failure
            }
            self.root = root
            rootMetadata = metadata
            self.started = started
            lastProgress = started
            self.shape = shape
            self.listingLimit = listingLimit
            self.shouldEnterFolder = shouldEnterFolder
            self.onAccessDenied = onAccessDenied
            self.includeProgressSnapshots = includeProgressSnapshots
            self.directoryIndex = directoryIndex
            self.path = path
            self.tree = tree
        }

        deinit {
            fts_close(tree)
            free(path)
        }

        mutating func nextBatch() throws -> ScanProgress? {
            while true {
                errno = 0
                guard let entry = fts_read(tree) else {
                    if errno != 0 { throw ScanFailure.unavailable(errno) }
                    break
                }
                try Task.checkCancellation()
                let info = Int32(entry.pointee.fts_info)
                if info == FTS_DP { continue }

                let depth = Int(entry.pointee.fts_level)
                let excluded = depth > 0 && info == FTS_D && shape != .listing &&
                    (String(validatingCString: entry.pointee.fts_path).map { path in
                        MediaLibraryPolicy.isBoundary(path) || shouldEnterFolder?(path) == false
                    } ?? true)
                if info == FTS_D, excluded || (shape == .listing && depth == 1), fts_set(tree, entry, FTS_SKIP) != 0 {
                    throw ScanFailure.unavailable(errno)
                }
                let metadata = (info == FTS_NS || info == FTS_ERR) ? nil : entry.pointee.fts_statp?.pointee
                let unavailable = [FTS_DNR, FTS_ERR, FTS_NS, FTS_DC].contains(info)
                if depth == 0 && unavailable { throw ScanFailure.unavailable(entry.pointee.fts_errno == 0 ? EACCES : entry.pointee.fts_errno) }
                if info == FTS_DNR, let onAccessDenied, ScanFailure.unavailable(entry.pointee.fts_errno).isPermissionDenied,
                   let path = String(validatingCString: entry.pointee.fts_path) {
                    onAccessDenied(path)
                }
                if depth == 0, metadata.map({ FileIdentity(rootMetadata).identifiesDirectory($0) }) != true {
                    throw ScanFailure.directoryChanged
                }

                let length = Int(entry.pointee.fts_namelen)
                let name = withUnsafePointer(to: &entry.pointee.fts_name) { pointer in
                    String(bytes: UnsafeRawBufferPointer(start: pointer, count: length), encoding: .utf8)
                }

                if unavailable, ancestors.count > depth, ancestors[depth].name == name {
                    nodes[ancestors[depth].index].incomplete = true
                    if let directory = ancestors[depth].directory { directoryIndex?.invalidate(directory, skipped: 1) }
                    skipped += 1
                    ancestors.removeLast(ancestors.count - depth)
                    continue
                }
                if ancestors.count > depth { ancestors.removeLast(ancestors.count - depth) }
                if depth > 0, metadata?.st_dev != nil, metadata?.st_dev != rootMetadata.st_dev {
                    skipped += 1
                    if let parent = ancestors.last { nodes[parent.index].incomplete = true }
                    if let directory = ancestors.last?.directory { directoryIndex?.invalidate(directory, skipped: 1) }
                    continue
                }

                let kind: ItemKind
                switch info {
                case FTS_D, FTS_DNR: kind = .directory
                case FTS_F: kind = .file
                case FTS_SL, FTS_SLNONE: kind = .link
                default: kind = .unavailable
                }

                let hardLinked = kind == .file && (metadata?.st_nlink ?? 0) > 1
                let countsBytes: Bool
                var linkKey: LinkKey?
                if let metadata, hardLinked, metadata.st_mode & S_IFMT == S_IFREG {
                    let key = LinkKey(device: metadata.st_dev, inode: metadata.st_ino)
                    linkKey = key
                    countsBytes = countedLinks.insert(key).inserted
                } else {
                    countsBytes = metadata != nil
                }
                let originalAllocation = max(0, metadata?.st_blocks ?? 0) * 512
                let allocated = countsBytes && !(shape == .listing && kind == .directory) ? originalAllocation : 0
                let logical = countsBytes && kind != .directory ? max(0, metadata?.st_size ?? 0) : 0
                let parent = ancestors.last
                let identified = !unavailable && kind != .unavailable && name != nil && parent?.identified != false && metadata != nil
                let incomplete = unavailable || excluded || name == nil
                let index: Int
                if shape == .summary, depth > 1, let parent {
                    // Attribute every descendant to its first-level folder.
                    index = parent.index
                    nodes[index].allocated += allocated
                    nodes[index].logical += logical
                    if incomplete { nodes[index].incomplete = true }
                } else {
                    index = nodes.count
                    nodes.append(ScanNode(
                        name: depth == 0 ? (root.lastPathComponent.isEmpty ? "/" : root.lastPathComponent) : name ?? "Unreadable filename",
                        kind: kind, parent: parent?.index, identity: identified ? metadata.map(FileIdentity.init) : nil,
                        allocated: allocated, logical: logical, incomplete: incomplete
                    ))
                    if let parent { nodes[parent.index].children.append(index) }
                }
                if kind == .directory {
                    directories += 1
                    let directory = directoryIndex?.directory(
                        String(cString: entry.pointee.fts_path), parent: parent?.directory,
                        identity: identified ? metadata.map(FileIdentity.init) : nil,
                        allocated: allocated, complete: !incomplete
                    )
                    if !unavailable && !excluded { ancestors.append((index, name, identified, directory)) }
                } else {
                    if kind != .unavailable { files += 1 }
                    if let directory = parent?.directory {
                        directoryIndex?.item(in: directory, allocated: allocated, logical: logical,
                                             countsFile: kind != .unavailable, complete: !incomplete,
                                             regularName: kind == .file ? name : nil,
                                             identity: identified ? metadata.map(FileIdentity.init) : nil,
                                             originalAllocation: originalAllocation)
                        if let linkKey {
                            if countsBytes {
                                directoryIndex?.recordHardLink(linkKey, winnerIn: directory)
                            } else {
                                directoryIndex?.recordDuplicateHardLink(linkKey, in: directory)
                            }
                        }
                    }
                }
                if incomplete { skipped += 1 }
                entries += 1
                observedBytes += allocated
                if let listingLimit, nodes.count - 1 >= listingLimit { break }

                let publishesSnapshots = shape == .summary && includeProgressSnapshots
                let firstSummary = publishesSnapshots && entries == 2
                let firstContents = publishesSnapshots && depth > 1 && !reportedContents && (allocated > 0 || logical > 0)
                if entries.isMultiple(of: 128) || firstSummary || firstContents {
                    let now = Date()
                    let interval = shape == .summary ? ScanProgress.summaryInterval : ScanProgress.counterInterval
                    if now.timeIntervalSince(lastProgress) >= interval || firstSummary || firstContents {
                        lastProgress = now
                        if publishesSnapshots {
                            if firstContents { reportedContents = true }
                            return .folder(root, nodes: nodes, entries: entries, bytes: observedBytes, files: files,
                                           directories: directories, skipped: skipped, duration: now.timeIntervalSince(started))
                        }
                        return ScanProgress(entries: entries, bytes: observedBytes)
                    }
                }
            }
            return nil
        }

        mutating func finish() throws -> ScanResult {
            guard !nodes.isEmpty else { throw ScanFailure.notDirectory }
            try rollUp(&nodes)
            return ScanResult(
                rootURL: root, nodes: nodes, files: files, directories: directories,
                skipped: skipped, duration: Date().timeIntervalSince(started)
            )
        }
    }

    static func rollUp(_ nodes: inout [ScanNode]) throws {
        for index in nodes.indices.dropFirst().reversed() {
            if index.isMultiple(of: 1024) { try Task.checkCancellation() }
            guard let parent = nodes[index].parent else { continue }
            nodes[parent].allocated += nodes[index].allocated
            nodes[parent].logical += nodes[index].logical
            if nodes[index].incomplete { nodes[parent].incomplete = true }
        }
    }
}
