@testable import AtlasCore
import Darwin
import Foundation
import Testing

@Test func totalsIncludeNestedFilesAndCountHardLinksOnce() throws {
    let fixture = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let folder = fixture.appending(path: "Nested")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: fixture) }

    let file = folder.appending(path: "data.bin")
    try Data(repeating: 0x41, count: 32_768).write(to: file)
    try FileManager.default.linkItem(at: file, to: fixture.appending(path: "alias.bin"))
    try FileManager.default.createSymbolicLink(at: folder.appending(path: "loop"), withDestinationURL: fixture)

    let scan = try DiskScanner.scan(fixture)
    let root = scan.nodes[0]
    let nested = try #require(root.children.map { scan.nodes[$0] }.first { $0.name == "Nested" })
    let entries = nested.children.map { scan.nodes[$0] }
    #expect(scan.nodes.count == 5)
    #expect(scan.files == 3)
    #expect(entries.contains { $0.name == "loop" && $0.children.isEmpty })
    let hardLinks = scan.nodes.filter { ["data.bin", "alias.bin"].contains($0.name) }
    #expect(hardLinks.filter { $0.logical == 32_768 }.count == 1)
    #expect(hardLinks.filter { $0.allocated > 0 }.count == 1)
    #expect(root.allocated >= hardLinks.map(\.allocated).reduce(0, +))
    #expect(root.allocated >= nested.allocated)
}

@Test func missingRootFailsCleanly() {
    #expect(throws: (any Error).self) {
        try DiskScanner.scan(URL(filePath: "/private/tmp/\(UUID())"))
    }
}

@Test(.enabled(if: FileManager.default.fileExists(atPath: "/System/Volumes/Data/Users")))
func dataVolumeUsersCanBeOpenedFromTheDriveOverview() throws {
    let volume = URL(filePath: "/System/Volumes/Data", directoryHint: .isDirectory)
    let listing = try DiskScanner.listFolder(volume)
    let index = try #require(listing.nodes[0].children.first { listing.nodes[$0].name == "Users" })
    let expected = try #require(listing.nodes[index].identity)
    let users = try DiskScanner.listFolder(listing.url(for: index), expectedDirectory: expected)
    #expect(users.nodes[0].identity?.isSameFile(as: expected) == true)
}

@Test func trashCandidateRejectsAChangedFileAndTheScanRoot() throws {
    let fixture = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: fixture) }
    let file = fixture.appending(path: "original.txt")
    try Data("original".utf8).write(to: file)
    let scan = try DiskScanner.scan(fixture)
    #expect(TrashItem(scan: scan, index: 0) == nil)
    let item = try #require(TrashItem(scan: scan, index: 1))
    #expect(item.isValid())
    try Data("replacement".utf8).write(to: file, options: .atomic)
    #expect(!item.isValid())
    #expect(throws: (any Error).self) { try item.moveToTrash() }
    #expect(try String(contentsOf: file, encoding: .utf8) == "replacement")
}

@Test func treemapPreservesAreaAndOmitsZeros() {
    let bounds = CGRect(x: 2, y: 3, width: 100, height: 80)
    let rectangles = Treemap.rectangles(weights: [9, 3, 0, 4], within: bounds)
    #expect(rectangles[2] == .zero)
    for (index, fraction) in [(0, 9.0 / 16), (1, 3.0 / 16), (3, 4.0 / 16)] {
        let rect = rectangles[index]
        #expect(bounds.contains(rect))
        #expect(abs(rect.width * rect.height - bounds.width * bounds.height * fraction) < 0.001)
    }
}

@Test func trashMovesOnlyTheSelectedFixtureFile() throws {
    let fixture = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: fixture) }
    let file = fixture.appending(path: "Space Atlas Test \(UUID()).txt")
    let sibling = fixture.appending(path: "Keep.txt")
    try Data("disposable fixture".utf8).write(to: file)
    try Data("keep".utf8).write(to: sibling)
    let scan = try DiskScanner.scan(fixture)
    let index = try #require(scan.nodes.firstIndex { $0.name == file.lastPathComponent })
    let item = try #require(TrashItem(scan: scan, index: index))

    let trashedFile = try #require(try item.moveToTrash())
    defer { try? FileManager.default.removeItem(at: trashedFile) }
    #expect(!FileManager.default.fileExists(atPath: file.path))
    #expect(try String(contentsOf: trashedFile, encoding: .utf8) == "disposable fixture")
    #expect(FileManager.default.fileExists(atPath: sibling.path))
}

@Test func bulkScanMatchesPOSIXMetadataAndSeesChangesOnRescan() async throws {
    let fixture = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let nested = fixture.appending(path: ".nested")
    let file = nested.appending(path: "café.bin")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: fixture) }
    #expect(FileManager.default.createFile(atPath: file.path, contents: nil))
    let handle = try FileHandle(forWritingTo: file)
    try handle.truncate(atOffset: 8 * 1024 * 1024)
    try handle.close()
    try FileManager.default.createSymbolicLink(at: fixture.appending(path: "loop"), withDestinationURL: fixture)

    let first = try await DiskScanner.scanConcurrently(fixture)
    #expect(first.usedBulkMetadata == BulkScanner.supports(first.rootURL))
    let index = try #require(first.nodes.firstIndex { $0.name == file.lastPathComponent })
    let entry = first.nodes[index]
    var metadata = stat()
    #expect(lstat(file.path, &metadata) == 0)
    #expect(entry.logical == metadata.st_size)
    #expect(entry.allocated == metadata.st_blocks * 512)
    #expect(entry.identity?.matches(first.url(for: index)) == true)
    #expect(first.nodes.count == 4)

    try FileManager.default.removeItem(at: file)
    try Data(repeating: 42, count: 100).write(to: nested.appending(path: "new.bin"))
    let second = try await DiskScanner.scanConcurrently(fixture)
    #expect(second.usedBulkMetadata == BulkScanner.supports(second.rootURL))
    #expect(!second.nodes.contains { $0.name == file.lastPathComponent })
    #expect(second.nodes.contains { $0.name == "new.bin" && $0.logical == 100 })
}

@Test func concurrentScanCountsLinksOnceAcrossFolders() async throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? manager.removeItem(at: root) }
    let folders = ["a", "b", "c", "d"].map { root.appending(path: $0) }
    for folder in folders { try manager.createDirectory(at: folder, withIntermediateDirectories: true) }
    let file = folders[0].appending(path: "shared.bin")
    try Data(repeating: 0x41, count: 32_768).write(to: file)
    for folder in folders.dropFirst() {
        try manager.linkItem(at: file, to: folder.appending(path: "shared.bin"))
    }

    let result = try await DiskScanner.scanConcurrently(root)
    #expect(result.nodes[0].logical == 32_768)
    #expect(result.files == 4)
    let charged = try #require(result.nodes.indices.first { result.nodes[$0].name == "shared.bin" && result.nodes[$0].logical > 0 })
    if result.usedBulkMetadata { #expect(result.url(for: charged).deletingLastPathComponent().lastPathComponent == "a") }
}

@Test func folderSummaryMatchesFullWalkWithoutRetainingDescendants() async throws {
    let manager = FileManager.default
    let fixture = manager.temporaryDirectory.appending(path: UUID().uuidString)
    let deeper = fixture.appending(path: "A/Nested")
    let other = fixture.appending(path: "B")
    try manager.createDirectory(at: deeper, withIntermediateDirectories: true)
    defer { try? manager.removeItem(at: fixture) }
    try manager.createDirectory(at: other, withIntermediateDirectories: true)
    let shared = deeper.appending(path: "shared.bin")
    try Data(repeating: 23, count: 16_384).write(to: shared)
    try manager.linkItem(at: shared, to: other.appending(path: "shared.bin"))
    try manager.linkItem(at: shared, to: fixture.appending(path: "shared.bin"))
    try Data(repeating: 42, count: 5000).write(to: other.appending(path: "extra.bin"))
    try manager.createSymbolicLink(at: deeper.appending(path: "loop"), withDestinationURL: fixture)

    let (root, metadata) = try DiskScanner.scanRoot(fixture)
    let serial = try DiskScanner.scan(fixture)
    let serialSummary = try DiskScanner.scanUsingFTS(root, metadata: metadata, started: .now,
                                                    shape: .summary, progress: { _ in })
    let concurrent = try await DiskScanner.scanConcurrently(fixture)
    let concurrentSummary = try await DiskScanner.scanFolder(fixture)
    for (full, summary) in [(serial, serialSummary), (concurrent, concurrentSummary)] {
        #expect(summary.nodes.count == 4)
        #expect(summary.files == full.files)
        #expect(summary.directories == full.directories)
        #expect(summary.nodes[0].logical == full.nodes[0].logical)
        #expect(summary.nodes[0].allocated == full.nodes[0].allocated)
        for child in summary.nodes.dropFirst() {
            let original = try #require(full.nodes.first { $0.name == child.name && $0.parent == 0 })
            #expect(child.children.isEmpty)
            #expect(child.allocated == original.allocated)
            #expect(child.logical == original.logical)
            #expect(child.identity == original.identity)
        }
    }
}

@Test func previousFolderViewSurvivesReopeningAndLiveScanReadsNewFiles() async throws {
    let manager = FileManager.default
    let fixture = manager.temporaryDirectory.appending(path: UUID().uuidString)
    let browse = fixture.appending(path: "Browse")
    let folder = browse.appending(path: "Docs")
    let cacheDirectory = fixture.appending(path: "Cache")
    try manager.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? manager.removeItem(at: fixture) }
    try Data(repeating: 1, count: 120).write(to: folder.appending(path: "First.txt"))

    let initial = try DiskScanner.listFolder(browse)
    #expect(initial.nodes.count == 2)
    let docs = try #require(initial.nodes.last)
    #expect(docs.name == "Docs")
    #expect(docs.allocated == 0)
    let expected = try #require(docs.identity)
    let folderURL = initial.url(for: 1)
    let observedAt = Date(timeIntervalSinceReferenceDate: 9000)
    let first = try await DiskScanner.scanFolder(folderURL, expectedDirectory: expected)
    #expect(first.nodes[0].logical == 120)
    let writer = FolderScanCache(directory: cacheDirectory)
    try await writer.save(FolderSnapshot(scan: first, verifiedAt: observedAt))

    try Data(repeating: 3, count: 240).write(to: folder.appending(path: "New.txt"))
    let reopened = FolderScanCache(directory: cacheDirectory)
    let previous = try #require(await reopened.load(folderURL, expectedDirectory: expected))
    #expect(previous.verifiedAt == observedAt)
    #expect(previous.scan.nodes.map(\.name) == ["Docs", "First.txt"])

    let updated = try await DiskScanner.scanFolder(folderURL, expectedDirectory: expected)
    #expect(updated.nodes[0].logical == 360)
    #expect(updated.nodes.contains { $0.name == "New.txt" })

    let moved = browse.appending(path: "Renamed")
    try manager.moveItem(at: folder, to: moved)
    try manager.createSymbolicLink(at: folder, withDestinationURL: moved)
    #expect(await reopened.load(folderURL, expectedDirectory: expected) == nil)
    await #expect(throws: ScanFailure.self) { try await DiskScanner.scanFolder(folderURL, expectedDirectory: expected) }

    let linkedParent = fixture.resolvingSymlinksInPath().appending(path: "Linked Parent")
    try manager.createSymbolicLink(at: linkedParent, withDestinationURL: browse)
    #expect(throws: ScanFailure.self) {
        try DiskScanner.listFolder(linkedParent.appending(path: "Renamed"), expectedDirectory: expected)
    }
}

@Test func folderProgressPublishesImmediateEntriesForBothWalkers() async throws {
    let manager = FileManager.default
    let fixture = manager.temporaryDirectory.appending(path: UUID().uuidString)
    let nested = fixture.appending(path: "Documents/Archive")
    try manager.createDirectory(at: nested, withIntermediateDirectories: true)
    defer { try? manager.removeItem(at: fixture) }
    try Data(repeating: 7, count: 8192).write(to: nested.appending(path: "Draft.bin"))
    try Data(repeating: 5, count: 4096).write(to: fixture.appending(path: "Notes.bin"))

    let (root, metadata) = try DiskScanner.scanRoot(fixture)
    let listing = try DiskScanner.listFolder(root)
    for useBulk in [false, true] {
        if useBulk && !BulkScanner.supports(root) { continue }
        let (updates, continuation) = AsyncStream<ScanProgress>.makeStream()
        let report: @Sendable (ScanProgress) -> Void = { continuation.yield($0) }
        let final: ScanResult
        if useBulk {
            final = try await BulkScanner.scan(root, metadata: metadata, started: .now,
                                               summarize: true, progress: report)
        } else {
            final = try DiskScanner.scanUsingFTS(root, metadata: metadata, started: .now,
                                                 shape: .summary, progress: report)
        }
        continuation.finish()

        var samples = [ScanProgress]()
        for await update in updates { samples.append(update) }
        #expect(samples.count >= 2)
        let first = try #require(samples.first)
        let partial = try #require(first.snapshot)
        #expect(partial.nodes.count > 1)
        #expect(partial.nodes.count <= final.nodes.count)
        #expect(partial.nodes[0].allocated == first.bytes)
        #expect(partial.nodes[0].logical == partial.nodes.dropFirst().reduce(0) { $0 + $1.logical })
        #expect(partial.nodes.dropFirst().allSatisfy { $0.parent == 0 && $0.children.isEmpty })
        let merged = partial.includingUnmeasuredEntries(from: listing)
        #expect(Set(merged.nodes.dropFirst().map(\.name)) == ["Documents", "Notes.bin"])
        #expect(merged.nodes[0].allocated == partial.nodes[0].allocated)
        #expect(merged.nodes[0].logical == merged.nodes.dropFirst().reduce(0) { $0 + $1.logical })
        #expect(final.nodes.first { $0.name == "Documents" }?.logical == 8192)
    }
}

@Test func focusedTreemapGroupsSmallTilesWithoutLosingTheirArea() throws {
    let weights: [Int64] = [720, 210, 40, 20, 7, 3, 0]
    let bounds = CGRect(x: 0, y: 0, width: 450, height: 300)
    let layout = Treemap.focused(weights: weights, within: bounds)
    let grouped = try #require(layout.last)
    #expect(grouped.indices.count > 1)
    #expect(layout.flatMap(\.indices).sorted() == Array(0..<6))
    #expect(layout[0].indices == [0])
    for tile in layout {
        let weight = tile.indices.reduce(0) { $0 + weights[$1] }
        let expected = bounds.width * bounds.height * Double(weight) / 1000
        #expect(abs(tile.rect.width * tile.rect.height - expected) < 0.01)
    }
}

@Test func focusedTreemapKeepsVisibleTilesThroughSmallRankChanges() {
    let bounds = CGRect(x: 0, y: 0, width: 480, height: 420)
    let previous = [0, 2, 3, 4]
    let close: [Int64] = [100, 99, 98, 97, 96, 95]
    let stable = Treemap.focused(weights: close, within: bounds, keeping: previous)
    #expect(stable.filter { !$0.isGroup }.flatMap(\.indices) == previous)

    let changed: [Int64] = [100, 190, 98, 97, 96, 95]
    let updated = Treemap.focused(weights: changed, within: bounds, keeping: previous)
    #expect(updated.filter { !$0.isGroup }.flatMap(\.indices).contains(1))
}

@Test func bottomStripShowsSmallItemsUnderOneDominantFolder() throws {
    let bounds = CGRect(x: 3, y: 7, width: 480, height: 300)
    let weights: [Int64] = [9500, 150, 120, 100, 80, 50, 0]
    let tiles = Treemap.withBottomStrip(weights: weights, within: bounds)
    #expect(tiles.map(\.indices) == (0..<6).map { [$0] })
    #expect(tiles.allSatisfy { !$0.isGroup })

    let main = try #require(tiles.first)
    let strip = tiles.dropFirst()
    #expect(main.rect == CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: bounds.height - 40))
    var x = bounds.minX
    for tile in strip {
        #expect(abs(tile.rect.minX - x) < 0.001)
        #expect(tile.rect.minY == main.rect.maxY)
        #expect(tile.rect.maxY == bounds.maxY)
        #expect(tile.rect.height >= 40)
        #expect(tile.rect.width >= 52)
        x = tile.rect.maxX
    }
    #expect(x == bounds.maxX)
}

@Test func bottomStripKeepsProportionalHeightAndGroupsOnlyWhatDoesNotFit() throws {
    let bounds = CGRect(x: 11, y: 17, width: 240, height: 400)
    let weights: [Int64] = [55, 800, 45, 30, 25, 20, 15, 10, 0]
    let tiles = Treemap.withBottomStrip(weights: weights, within: bounds)
    #expect(tiles.flatMap(\.indices).sorted() == Array(0..<8))
    #expect(tiles.filter { !$0.isGroup }.map(\.indices) == [[1], [0], [2]])

    let group = try #require(tiles.last)
    #expect(group.isGroup)
    #expect(group.indices == [3, 4, 5, 6, 7])
    #expect(abs(group.rect.height - 80) < 0.001)
    #expect(group.rect.maxX == bounds.maxX)
    #expect(group.rect.maxY == bounds.maxY)
    let main = try #require(tiles.first)
    #expect(abs(main.rect.maxY - group.rect.minY) < 0.001)
    var x = bounds.minX
    for tile in tiles.dropFirst() {
        #expect(abs(tile.rect.minX - x) < 0.001)
        #expect(tile.rect.width >= 52)
        #expect(tile.rect.minY == group.rect.minY)
        #expect(tile.rect.maxY == group.rect.maxY)
        x = tile.rect.maxX
    }
    #expect(x == bounds.maxX)
}
