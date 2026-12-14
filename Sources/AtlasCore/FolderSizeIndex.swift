import Foundation

package struct ScannedFile: Sendable, Equatable {
    package let name: String
    package let bytes: Int64

    package init(name: String, bytes: Int64) {
        self.name = name
        self.bytes = bytes
    }
}

/// Stores aggregate metadata per directory. Open a view with one shallow listing.
package struct FolderSizeIndex: Sendable {
    private struct Directory: Sendable {
        let identity: FileIdentity?
        let ownAllocation: Int64
        let entered: Bool
        var allocated: Int64
        var logical: Int64 = 0
        var files = 0
        var directories = 1
        var directEntries = 0
        var skipped = 0
        var complete: Bool
        var hasUncountedHardLinks = false
        var children: [Int] = []
    }

    private struct Entry: Sendable {
        let path: String
        let parent: Int?
        var size: Directory
    }

    private let entries: [Entry]
    private let indices: [String: Int]
    package let largestFiles: [ScannedFile]

    /// A parent includes all its children's bytes. Expand the largest remaining
    /// branch first, keeping only enough candidates to fill the ranking.
    func trendRecords(at date: Date, tracking paths: some Sequence<String>) -> [FolderSizeRecord] {
        guard !entries.isEmpty else { return [] }
        var selected = Set<Int>()
        var candidates: [Int] = []
        var parent = 0
        while selected.count < 12 {
            let remaining = 12 - selected.count
            for child in entries[parent].size.children {
                let size = entries[child].size
                guard size.entered, size.allocated > 0 || size.logical > 0 else { continue }
                if candidates.count == remaining, let last = candidates.last,
                   size.allocated < entries[last].size.allocated { continue }
                let position = candidates.firstIndex {
                    let other = entries[$0]
                    return size.allocated == other.size.allocated
                        ? entries[child].path < other.path : size.allocated > other.size.allocated
                } ?? candidates.endIndex
                if position < remaining {
                    candidates.insert(child, at: position)
                    if candidates.count > remaining { candidates.removeLast() }
                }
            }
            guard !candidates.isEmpty else { break }
            parent = candidates.removeFirst()
            selected.insert(parent)
        }
        // Keep measuring previous leaders even after a cleanup drops them out of the top 12.
        for path in paths {
            if let index = indices[path], index != 0, entries[index].size.entered { selected.insert(index) }
        }
        return selected.map { index in
            let entry = entries[index]
            let size = entry.size
            return FolderSizeRecord(path: FolderAccess.path(entry.path),
                                    rootURL: URL(filePath: entry.path, directoryHint: .isDirectory),
                                    recordedAt: date, allocated: size.allocated, logical: size.logical,
                                    files: size.files, directories: size.directories,
                                    incomplete: !size.complete || size.hasUncountedHardLinks)
        }
    }

    /// O(1) lookup for a shallow preview. Never enumerate a directory on hover.
    package func measuredSize(at url: URL, identity: FileIdentity) -> (allocated: Int64, logical: Int64)? {
        guard let index = indices[FolderAccess.path(url.path)] else { return nil }
        let directory = entries[index].size
        guard directory.identity == identity, directory.entered, directory.complete,
              !directory.hasUncountedHardLinks else { return nil }
        return (directory.allocated, directory.logical)
    }

    package func measuredFileCount(at url: URL, identity: FileIdentity) -> Int? {
        guard let index = indices[FolderAccess.path(url.path)] else { return nil }
        let directory = entries[index].size
        guard directory.identity == identity, directory.entered, directory.complete else { return nil }
        return directory.files
    }

    package func view(at url: URL, expectedDirectory: FileIdentity?) throws -> ScanResult? {
        guard let view = try browsingView(at: url, expectedDirectory: expectedDirectory), view.matchesMeasurement else { return nil }
        return view.scan
    }

    /// List immediate entries once and attach totals from the initial walk. A changed or
    /// partly measured folder can still be browsed without starting another walk.
    package func browsingView(at url: URL, expectedDirectory: FileIdentity?) throws -> (scan: ScanResult, matchesMeasurement: Bool)? {
        let path = FolderAccess.path(url.standardizedFileURL.path)
        guard let index = indices[path] else { return nil }
        let measured = entries[index].size
        guard measured.entered, let identity = measured.identity else { return nil }
        let (root, metadata) = try DiskScanner.scanRoot(url, expectedDirectory: expectedDirectory)
        guard identity.isSameFile(as: FileIdentity(metadata)) else { return nil }
        let listing = try DiskScanner.listDirectory(root, metadata: metadata)

        var nodes = listing.nodes
        nodes[0].allocated = 0
        nodes[0].logical = 0
        var missingTotals = measured.hasUncountedHardLinks || listing.skipped > 0
        for i in nodes.indices.dropFirst() {
            if i.isMultiple(of: 256) { try Task.checkCancellation() }
            guard let childIdentity = nodes[i].identity else {
                missingTotals = true
                continue
            }
            guard nodes[i].kind == .directory else { continue }
            let childPath = path == "/" ? "/" + nodes[i].name : path + "/" + nodes[i].name
            guard let childIndex = indices[childPath], entries[childIndex].size.identity == childIdentity else {
                nodes[i].incomplete = true
                missingTotals = true
                continue
            }
            let child = entries[childIndex].size
            nodes[i].allocated = child.allocated
            nodes[i].logical = child.logical
            nodes[i].incomplete = !child.complete
        }
        try DiskScanner.rollUp(&nodes)
        let matchesMeasurement = !missingTotals && listing.nodes[0].identity == identity
            && nodes.count - 1 == measured.directEntries && nodes[0].logical == measured.logical
            && nodes[0].allocated == measured.allocated - measured.ownAllocation && identity.matches(root)
        // The shallow listing uses zero for directory blocks. A scanned root uses lstat's allocation.
        nodes[0].allocated += max(0, metadata.st_blocks) * 512
        nodes[0].incomplete = !measured.complete || missingTotals
        let scan = ScanResult(rootURL: root, nodes: nodes, files: measured.files, directories: measured.directories,
                              skipped: max(measured.skipped, listing.skipped), duration: listing.duration)
        return (scan, matchesMeasurement)
    }

    package func overview(at url: URL, expectedDirectory: FileIdentity?) throws -> ScanResult? {
        let path = FolderAccess.path(url.standardizedFileURL.path)
        guard let root = indices[path],
              expectedDirectory.map({ entries[root].size.identity?.isSameFile(as: $0) == true }) ?? true else { return nil }
        var nodes: [ScanNode] = []
        var pending = [(index: root, parent: Int?.none, level: 0)]
        var cursor = 0
        let limit = 384
        while cursor < pending.count {
            try Task.checkCancellation()
            let (current, parent, level) = pending[cursor]
            let entry = entries[current]
            let size = entry.size
            let name = entry.path.split(separator: "/").last.map(String.init) ?? "/"
            let index = nodes.count
            nodes.append(ScanNode(name: name, kind: .directory, parent: parent, identity: size.identity,
                                  allocated: size.allocated, logical: size.logical, incomplete: !size.complete))
            if let parent { nodes[parent].children.append(index) }
            cursor += 1
            guard level < 4, pending.count < limit else { continue }
            // Keep the largest branches without sorting the entire contents of a wide folder.
            var largest: [(index: Int, bytes: Int64)] = []
            let childLimit = min(12, limit - pending.count)
            for child in size.children {
                let entry = entries[child].size
                let bytes = max(entry.allocated, entry.logical)
                let position = largest.firstIndex { $0.bytes < bytes } ?? largest.endIndex
                guard position < childLimit else { continue }
                largest.insert((child, bytes), at: position)
                if largest.count > childLimit { largest.removeLast() }
            }
            pending.append(contentsOf: largest.map { ($0.index, index, level + 1) })
        }
        return ScanResult(rootURL: url, nodes: nodes, files: entries[root].size.files,
                          directories: entries[root].size.directories, skipped: entries[root].size.skipped, duration: 0)
    }

    /// Only the scan's serial collector uses this builder. Workers send their listings to the collector.
    final class Builder {
        private struct HardLinkGroup {
            var winnerDir: Int
            var lossDirs: [Int] = []
        }

        private var entries: [Entry] = []
        private var hardLinks: [DiskScanner.LinkKey: HardLinkGroup] = [:]
        private let captureLargestFiles: Bool
        private var leaders: [(identity: FileIdentity, file: ScannedFile)] = []
        var usesLexicographicLinks = false

        init(captureLargestFiles: Bool = false) {
            self.captureLargestFiles = captureLargestFiles
        }

        // Keep only three names during the walk. For hard links, rank each name
        // with its original size and keep the earliest name regardless of read order.
        private func rank(_ name: String, bytes: Int64, identity: FileIdentity) {
            if leaders.count == 3, bytes < leaders[2].file.bytes { return }
            if let match = leaders.firstIndex(where: { $0.identity.isSameFile(as: identity) }) {
                guard name.utf8.lexicographicallyPrecedes(leaders[match].file.name.utf8) else { return }
                leaders.remove(at: match)
            }
            let position = leaders.firstIndex {
                bytes == $0.file.bytes ? name.utf8.lexicographicallyPrecedes($0.file.name.utf8) : bytes > $0.file.bytes
            } ?? leaders.count
            guard position < 3 else { return }
            leaders.insert((identity, ScannedFile(name: name, bytes: bytes)), at: position)
            if leaders.count > 3 { leaders.removeLast() }
        }

        func directory(_ path: String, parent: Int?, identity: FileIdentity?, allocated: Int64, complete: Bool) -> Int {
            let index = entries.count
            if let parent {
                entries[parent].size.directEntries += 1
                entries[parent].size.children.append(index)
            }
            let size = Directory(identity: identity, ownAllocation: allocated, entered: complete, allocated: allocated,
                                 skipped: complete ? 0 : 1, complete: complete)
            entries.append(Entry(path: path, parent: parent, size: size))
            return index
        }

        func item(in parent: Int, allocated: Int64, logical: Int64, countsFile: Bool, complete: Bool,
                  regularName: String? = nil, identity: FileIdentity? = nil, originalAllocation: Int64? = nil) {
            if captureLargestFiles, complete, let regularName, let identity {
                rank(regularName, bytes: originalAllocation ?? allocated, identity: identity)
            }
            entries[parent].size.directEntries += 1
            entries[parent].size.allocated += allocated
            entries[parent].size.logical += logical
            if countsFile { entries[parent].size.files += 1 }
            if !complete { invalidate(parent, skipped: 1) }
        }

        func recordHardLink(_ key: DiskScanner.LinkKey, winnerIn directory: Int) {
            if var existing = hardLinks[key] {
                existing.lossDirs.append(existing.winnerDir)
                existing.winnerDir = directory
                hardLinks[key] = existing
            } else {
                hardLinks[key] = HardLinkGroup(winnerDir: directory)
            }
        }

        func recordDuplicateHardLink(_ key: DiskScanner.LinkKey, in directory: Int) {
            if var existing = hardLinks[key] {
                existing.lossDirs.append(directory)
                hardLinks[key] = existing
            }
        }

        func removeLinkBytes(in parent: Int, allocated: Int64, logical: Int64) {
            entries[parent].size.allocated -= allocated
            entries[parent].size.logical -= logical
        }

        func invalidate(_ folder: Int, skipped: Int) {
            entries[folder].size.complete = false
            entries[folder].size.skipped += skipped
        }

        private func lowestCommonAncestor(_ first: Int, _ second: Int) -> Int {
            var a = first
            var b = second
            while a != b {
                if a > b {
                    guard let parent = entries[a].parent else { return a }
                    a = parent
                } else {
                    guard let parent = entries[b].parent else { return b }
                    b = parent
                }
            }
            return a
        }

        func finish() throws -> FolderSizeIndex {
            // Only branches containing a deduplicated hard link whose primary copy sits outside that branch
            // can undercount when opened alone; ancestor folders containing both copies stay exact.
            for group in hardLinks.values {
                let win = group.winnerDir
                for loss in group.lossDirs where loss != win {
                    let lca = lowestCommonAncestor(win, loss)
                    var cursor: Int? = loss
                    while let dir = cursor, dir != lca {
                        entries[dir].size.hasUncountedHardLinks = true
                        cursor = entries[dir].parent
                    }
                    if !usesLexicographicLinks {
                        var winCursor: Int? = win
                        while let dir = winCursor, dir != lca {
                            entries[dir].size.hasUncountedHardLinks = true
                            winCursor = entries[dir].parent
                        }
                    }
                }
            }
            var indices: [String: Int] = [:]
            indices.reserveCapacity(entries.count)
            for index in entries.indices.reversed() {
                if index.isMultiple(of: 1024) { try Task.checkCancellation() }
                let entry = entries[index]
                if let parent = entry.parent {
                    entries[parent].size.allocated += entry.size.allocated
                    entries[parent].size.logical += entry.size.logical
                    entries[parent].size.files += entry.size.files
                    entries[parent].size.directories += entry.size.directories
                    entries[parent].size.skipped += entry.size.skipped
                    if !entry.size.complete { entries[parent].size.complete = false }
                }
                let path = FolderAccess.path(entry.path)
                indices[path] = index
            }
            return FolderSizeIndex(entries: entries, indices: indices, largestFiles: leaders.map(\.file))
        }
    }
}
