import Darwin
import Foundation

/// Reads directory batches concurrently on APFS. Only the collector mutates the
/// tree and counts hard links, so size accounting also works across workers.
enum BulkScanner {
    enum Failure: Error { case unsupported }

    private struct Folder: Sendable {
        let path: String
        let node: Int
        let inode: UInt64
        let directory: Int?
    }

    private struct Entry: Sendable {
        var node: ScanNode
        let inode: UInt64
        let hasHardLinks: Bool
    }

    private struct Listing: Sendable {
        let folder: Folder
        var entries: [Entry] = []
        var skipped = 0
        var accessDenied = false
    }

    private struct CountedLink {
        let node: Int
        let path: String
        let allocated: Int64
        let logical: Int64
        let directory: Int?
    }

    private static let common = [
        UInt32(ATTR_CMN_RETURNED_ATTRS), UInt32(ATTR_CMN_ERROR), UInt32(ATTR_CMN_NAME),
        UInt32(ATTR_CMN_DEVID), UInt32(ATTR_CMN_OBJTYPE), UInt32(ATTR_CMN_CHGTIME),
        UInt32(ATTR_CMN_FLAGS), UInt32(ATTR_CMN_FILEID),
    ].reduce(0, |)
    private static let directory = UInt32(ATTR_DIR_MOUNTSTATUS | ATTR_DIR_ALLOCSIZE)
    private static let file = UInt32(ATTR_FILE_LINKCOUNT | ATTR_FILE_ALLOCSIZE | ATTR_FILE_DATALENGTH)
    private static let bufferSize = 64 * 1024

    static func supports(_ url: URL) -> Bool {
        var volume = statfs()
        let status = url.withUnsafeFileSystemRepresentation { statfs($0!, &volume) }
        return status == 0 && volume.f_flags & UInt32(MNT_LOCAL) != 0 &&
            withUnsafePointer(to: &volume.f_fstypename) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MFSNAMELEN)) {
                    strcmp($0, "apfs") == 0
                }
            }
    }

    static func scan(
        _ root: URL, metadata: stat, started: Date,
        summarize: Bool = false,
        shouldEnterFolder: (@Sendable (String) -> Bool)? = nil,
        onAccessDenied: (@Sendable (String) -> Void)? = nil,
        includeProgressSnapshots: Bool = true,
        directoryIndex: FolderSizeIndex.Builder? = nil,
        checkpoint: (@Sendable (ScanProgress) async throws -> Void)? = nil,
        progress: @Sendable (ScanProgress) -> Void
    ) async throws -> ScanResult {
        // Leave CPU capacity for navigation and rendering during a scan.
        let maxWorkers = min(5, max(1, ProcessInfo.processInfo.activeProcessorCount - 1))
        let device = metadata.st_dev
        let rootBytes = max(0, metadata.st_blocks) * 512
        var nodes = [ScanNode(
            name: root.lastPathComponent.isEmpty ? "/" : root.lastPathComponent,
            kind: .directory, parent: nil, identity: FileIdentity(metadata),
            allocated: rootBytes, logical: 0
        )]
        let rootDirectory = directoryIndex?.directory(root.path, parent: nil, identity: FileIdentity(metadata),
                                                     allocated: rootBytes, complete: true)
        var pending = [Folder(path: root.path, node: 0, inode: metadata.st_ino, directory: rootDirectory)]
        var countedLinks: [DiskScanner.LinkKey: CountedLink] = [:]
        if let directoryIndex { directoryIndex.usesLexicographicLinks = true }
        var files = 0
        var directories = 1
        var entries = 1
        var skipped = 0
        var observedBytes = rootBytes
        var lastProgress = started
        var reportedSummary = false
        var reportedContents = false

        try await withThrowingTaskGroup(of: [Listing].self) { group in
            var inFlight = 0
            while inFlight > 0 || !pending.isEmpty {
                try Task.checkCancellation()
                while inFlight < maxWorkers && !pending.isEmpty {
                    // Coalesce short directory reads once there is enough
                    // independent work to keep all workers busy.
                    let count = min(12, max(1, pending.count / maxWorkers))
                    let jobs = Array(pending.suffix(count))
                    pending.removeLast(count)
                    group.addTask {
                        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 8)
                        defer { buffer.deallocate() }
                        return try jobs.map { try read($0, on: device, buffer: buffer) }
                    }
                    inFlight += 1
                }

                guard let listings = try await group.next() else { break }
                inFlight -= 1
                for listing in listings {
                    let parent = listing.folder
                    let keepEntries = !summarize || parent.node == 0
                    if listing.skipped > 0 {
                        skipped += listing.skipped
                        nodes[parent.node].incomplete = true
                        if let directory = parent.directory { directoryIndex?.invalidate(directory, skipped: listing.skipped) }
                    }
                    if listing.accessDenied { onAccessDenied?(parent.path) }
                    for entry in listing.entries {
                        var node = entry.node
                        let index = keepEntries ? nodes.count : parent.node
                        entries += 1
                        if entry.hasHardLinks {
                            let key = DiskScanner.LinkKey(device: device, inode: entry.inode)
                            let path = parent.path + "/" + node.name
                            let previous = countedLinks[key]
                            if previous.map({ path.utf8.lexicographicallyPrecedes($0.path.utf8) }) ?? true {
                                if let previous {
                                    observedBytes -= previous.allocated
                                    nodes[previous.node].allocated -= previous.allocated
                                    nodes[previous.node].logical -= previous.logical
                                    if let directory = previous.directory {
                                        directoryIndex?.removeLinkBytes(in: directory, allocated: previous.allocated,
                                                                        logical: previous.logical)
                                    }
                                }
                                if let directory = parent.directory {
                                    directoryIndex?.recordHardLink(key, winnerIn: directory)
                                }
                                countedLinks[key] = CountedLink(node: index, path: path,
                                                                allocated: node.allocated, logical: node.logical,
                                                                directory: parent.directory)
                            } else {
                                if let directory = parent.directory {
                                    directoryIndex?.recordDuplicateHardLink(key, in: directory)
                                }
                                node.allocated = 0
                                node.logical = 0
                            }
                        }
                        if node.kind == .directory {
                            directories += 1
                            let path = parent.path == "/" ? "/" + node.name : parent.path + "/" + node.name
                            let excluded = MediaLibraryPolicy.isBoundary(path) || shouldEnterFolder?(path) == false
                            let directory = directoryIndex?.directory(path, parent: parent.directory, identity: node.identity,
                                                                      allocated: node.allocated, complete: !excluded)
                            if excluded {
                                node.incomplete = true
                                skipped += 1
                            } else {
                                pending.append(Folder(path: path, node: index, inode: entry.inode, directory: directory))
                            }
                        } else {
                            if node.kind != .unavailable { files += 1 }
                            if let directory = parent.directory {
                                directoryIndex?.item(in: directory, allocated: node.allocated, logical: node.logical,
                                                     countsFile: node.kind != .unavailable, complete: !node.incomplete,
                                                     regularName: node.kind == .file ? node.name : nil, identity: node.identity,
                                                     originalAllocation: entry.node.allocated)
                            }
                        }
                        if keepEntries {
                            nodes.append(node)
                            nodes[parent.node].children.append(index)
                        } else {
                            nodes[index].allocated += node.allocated
                            nodes[index].logical += node.logical
                            if node.incomplete { nodes[index].incomplete = true }
                        }
                        observedBytes += node.allocated
                    }
                }

                let now = Date()
                let publishesSnapshots = summarize && includeProgressSnapshots
                let firstContents = publishesSnapshots && !reportedContents && listings.contains {
                    $0.folder.node != 0 && !$0.entries.isEmpty
                }
                let interval = summarize ? ScanProgress.summaryInterval : ScanProgress.counterInterval
                if now.timeIntervalSince(lastProgress) >= interval || (publishesSnapshots && !reportedSummary) || firstContents {
                    lastProgress = now
                    let update: ScanProgress
                    if publishesSnapshots {
                        reportedSummary = true
                        if firstContents { reportedContents = true }
                        update = .folder(root, nodes: nodes, entries: entries, bytes: observedBytes, files: files,
                                         directories: directories, skipped: skipped, duration: now.timeIntervalSince(started))
                    } else {
                        update = ScanProgress(entries: entries, bytes: observedBytes)
                    }
                    progress(update)
                    try await checkpoint?(update)
                }
            }
        }

        try DiskScanner.rollUp(&nodes)
        return ScanResult(
            rootURL: root, nodes: nodes, files: files, directories: directories,
            skipped: skipped, duration: Date().timeIntervalSince(started), usedBulkMetadata: true
        )
    }

    static func listDirectory(
        _ root: URL, metadata: stat, started: Date = .now, limit: Int? = nil
    ) throws -> ScanResult {
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 8)
        defer { buffer.deallocate() }
        let folder = Folder(path: root.path, node: 0, inode: metadata.st_ino, directory: nil)
        let listing = try read(folder, on: metadata.st_dev, buffer: buffer, limit: limit)
        var nodes = [ScanNode(
            name: root.lastPathComponent.isEmpty ? "/" : root.lastPathComponent,
            kind: .directory, parent: nil, identity: FileIdentity(metadata),
            allocated: 0, logical: 0
        )]
        nodes.reserveCapacity(listing.entries.count + 1)
        var countedLinks: [DiskScanner.LinkKey: (index: Int, name: String)] = [:]
        var files = 0
        var directories = 1
        var skipped = listing.skipped

        for entry in listing.entries {
            var node = entry.node
            if node.kind == .directory {
                directories += 1
                node.allocated = 0
                node.logical = 0
            } else if node.kind != .unavailable {
                files += 1
            } else {
                skipped += 1
            }
            if entry.hasHardLinks {
                let key = DiskScanner.LinkKey(device: metadata.st_dev, inode: entry.inode)
                if let previous = countedLinks[key] {
                    if node.name.utf8.lexicographicallyPrecedes(previous.name.utf8) {
                        nodes[previous.index].allocated = 0
                        nodes[previous.index].logical = 0
                        countedLinks[key] = (nodes.count, node.name)
                    } else {
                        node.allocated = 0
                        node.logical = 0
                    }
                } else {
                    countedLinks[key] = (nodes.count, node.name)
                }
            }
            let index = nodes.count
            nodes.append(node)
            nodes[0].children.append(index)
        }
        if skipped > 0 { nodes[0].incomplete = true }
        try DiskScanner.rollUp(&nodes)
        return ScanResult(
            rootURL: root, nodes: nodes, files: files, directories: directories,
            skipped: skipped, duration: Date().timeIntervalSince(started), usedBulkMetadata: true
        )
    }

    private static func read(_ folder: Folder, on device: Int32, buffer: UnsafeMutableRawPointer, limit: Int? = nil) throws -> Listing {
        try Task.checkCancellation()
        var listing = Listing(folder: folder)
        let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        if fd < 0 {
            let error = ScanFailure.unavailable(errno)
            if folder.node == 0 { throw error }
            listing.accessDenied = error.isPermissionDenied
            listing.skipped = 1
            return listing
        }
        defer { close(fd) }
        var actual = stat()
        guard fstat(fd, &actual) == 0, actual.st_dev == device, actual.st_ino == folder.inode else {
            throw Failure.unsupported
        }
        var request = attrlist(
            bitmapcount: UInt16(ATTR_BIT_MAP_COUNT), reserved: 0, commonattr: common,
            volattr: 0, dirattr: directory, fileattr: file, forkattr: 0
        )
        while true {
            try Task.checkCancellation()
            let count = getattrlistbulk(fd, &request, buffer, bufferSize, UInt64(FSOPT_PACK_INVAL_ATTRS))
            if count == 0 { return listing }
            if count < 0 {
                let error = errno
                guard error == EACCES || error == EPERM else { throw Failure.unsupported }
                if folder.node == 0 { throw ScanFailure.unavailable(error) }
                listing.accessDenied = true
                listing.skipped += 1
                return listing
            }

            var offset = 0
            for _ in 0..<count {
                guard offset <= bufferSize - 72 else { throw Failure.unsupported }
                let entry = buffer.advanced(by: offset)
                let length = Int(entry.loadUnaligned(as: UInt32.self))
                guard length >= 72, length <= bufferSize - offset else { throw Failure.unsupported }
                offset += length
                if let node = try decode(entry, length: length, parent: folder.node, device: device) {
                    listing.entries.append(node)
                    if let limit, listing.entries.count >= limit { return listing }
                } else {
                    listing.skipped += 1
                }
            }
        }
    }

    private static func decode(
        _ entry: UnsafeRawPointer, length: Int, parent: Int, device: Int32
    ) throws -> Entry? {
        // Darwin packs these fields at four-byte boundaries in attribute
        // order. Directory and file groups have separate layouts.
        let returned = entry.loadUnaligned(fromByteOffset: 4, as: attribute_set_t.self)
        let error = entry.loadUnaligned(fromByteOffset: 24, as: UInt32.self)
        guard returned.commonattr & common == common, error == 0 else { throw Failure.unsupported }
        let flags = entry.loadUnaligned(fromByteOffset: 60, as: UInt32.self)
        if flags & UInt32(SF_FIRMLINK) != 0 { throw Failure.unsupported }
        if entry.loadUnaligned(fromByteOffset: 36, as: Int32.self) != device { return nil }
        let nameField = entry.loadUnaligned(fromByteOffset: 28, as: attrreference_t.self)
        let nameOffset = 28 + Int(nameField.attr_dataoffset)
        let nameLength = Int(nameField.attr_length)
        let type = entry.loadUnaligned(fromByteOffset: 40, as: UInt32.self)
        let isDirectory = type == VDIR.rawValue
        let validFields = isDirectory ? returned.dirattr & directory == directory : returned.fileattr & file == file
        guard validFields, nameOffset >= (isDirectory ? 84 : 92), nameLength > 1,
              nameLength <= length - nameOffset, entry.load(fromByteOffset: nameOffset + nameLength - 1, as: UInt8.self) == 0
        else { throw Failure.unsupported }

        let linkOrMount = entry.loadUnaligned(fromByteOffset: 72, as: UInt32.self)
        if isDirectory, linkOrMount & UInt32(DIR_MNTSTATUS_MNTPOINT) != 0 { return nil }
        let nameStart = entry.advanced(by: nameOffset).assumingMemoryBound(to: CChar.self)
        guard let name = String(validatingCString: nameStart) else { throw Failure.unsupported }
        let inode = entry.loadUnaligned(fromByteOffset: 64, as: UInt64.self)
        let changed = entry.loadUnaligned(fromByteOffset: 44, as: timespec.self)
        let identity = FileIdentity(device: device, inode: inode, changed: changed)
        let kind: ItemKind = isDirectory ? .directory
            : type == VREG.rawValue ? .file : type == VLNK.rawValue ? .link : .unavailable
        let allocated = max(0, entry.loadUnaligned(fromByteOffset: 76, as: Int64.self))
        let logical = isDirectory ? 0 : max(0, entry.loadUnaligned(fromByteOffset: 84, as: Int64.self))
        let node = ScanNode(name: name, kind: kind, parent: parent,
                            identity: kind == .unavailable ? nil : identity, allocated: allocated, logical: logical)
        return Entry(node: node, inode: inode, hasHardLinks: kind == .file && linkOrMount > 1)
    }
}
