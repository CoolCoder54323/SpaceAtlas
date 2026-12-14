@testable import AtlasCore
import Foundation
import Testing

@Test func indexedViewPreservesAccountingWithAnExcludedDescendant() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).resolvingSymlinksInPath()
    let branch = root.appending(path: "Branch")
    let hidden = branch.appending(path: "Deep/Hidden")
    try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try Data([1, 2, 3]).write(to: branch.appending(path: "here.bin"))
    try Data([4, 5, 6, 7]).write(to: hidden.appending(path: "excluded.bin"))
    let includes: @Sendable (String) -> Bool = { $0 != hidden.path }

    let measurement = try await DiskScanner.measureFolder(root, shouldEnterFolder: includes)
    let index = try #require(measurement.index)
    let cached = try index.view(at: branch, expectedDirectory: nil)
    let view = try #require(cached)
    let live = try await DiskScanner.scanFolder(branch, shouldEnterFolder: includes)
    #expect(view.skipped == 1)
    #expect(view.skipped == live.skipped)
    #expect(view.directories == live.directories)
    #expect(view.files == live.files)
    #expect(view.nodes[0].logical == live.nodes[0].logical)
    #expect(view.nodes[0].allocated == live.nodes[0].allocated)
    #expect(view.nodes.first { $0.name == "Deep" }?.incomplete == true)
}

@Test func indexedViewFallsBackWhenHardLinkAccountingDependsOnScope() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).resolvingSymlinksInPath()
    let branch = root.appending(path: "Z")
    try FileManager.default.createDirectory(at: branch, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appending(path: "A.bin")
    try Data([1, 2, 3]).write(to: file)
    try FileManager.default.linkItem(at: file, to: branch.appending(path: "link.bin"))

    let measurement = try await DiskScanner.measureFolder(root)
    let index = try #require(measurement.index)
    #expect(try index.view(at: branch, expectedDirectory: nil) == nil)
    let partial = try index.browsingView(at: branch, expectedDirectory: nil)
    let browsed = try #require(partial)
    #expect(!browsed.matchesMeasurement)
    #expect(browsed.scan.nodes[0].incomplete)
    #expect(browsed.scan.nodes.dropFirst().map(\.name) == ["link.bin"])
    let live = try await DiskScanner.scanFolder(branch)
    #expect(live.nodes[0].logical == 3)
}

@Test func guidedMeasurementRanksOnlyDistinctMeasuredFiles() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString).resolvingSymlinksInPath()
    let branch = root.appending(path: "Branch")
    let excluded = root.appending(path: "Excluded")
    try FileManager.default.createDirectory(at: branch, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: excluded, withIntermediateDirectories: false)
    let largest = branch.appending(path: "Z.bin")
    try Data(repeating: 1, count: 131_072).write(to: largest)
    try FileManager.default.linkItem(at: largest, to: root.appending(path: "A.bin"))
    for name in ["D.bin", "B.bin", "C.bin"] {
        try Data(repeating: 2, count: 32_768).write(to: branch.appending(path: name))
    }
    try Data(repeating: 3, count: 262_144).write(to: excluded.appending(path: "Hidden.bin"))
    try FileManager.default.createSymbolicLink(at: root.appending(path: "Alias"), withDestinationURL: largest)

    let include: @Sendable (String) -> Bool = { $0 != excluded.path }
    let normal = try await DiskScanner.measureFolder(root, shouldEnterFolder: include)
    #expect(normal.index?.largestFiles.isEmpty == true)
    let guided = try await DiskScanner.measureFolder(root, shouldEnterFolder: include, captureLargestFiles: true)
    #expect(guided.scan.nodes[0].allocated == normal.scan.nodes[0].allocated)
    let leaders = try #require(guided.index?.largestFiles)
    #expect(leaders.map(\.name) == ["A.bin", "B.bin", "C.bin"])
    let listing = try DiskScanner.listFolder(branch)
    #expect(leaders.first?.bytes == listing.nodes.first { $0.name == "Z.bin" }?.allocated)

    let (_, metadata) = try DiskScanner.scanRoot(root)
    let index = FolderSizeIndex.Builder(captureLargestFiles: true)
    _ = try DiskScanner.scanUsingFTS(root, metadata: metadata, started: .now, shape: .summary,
                                     shouldEnterFolder: include, directoryIndex: index, progress: { _ in })
    #expect(try index.finish().largestFiles == leaders)
}

@Test func measurementCheckpointFollowsProgressAndCanAbortTheWalk() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    let nested = root.appending(path: "Nested")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try Data(repeating: 1, count: 32_768).write(to: nested.appending(path: "data.bin"))

    let (events, stream) = AsyncStream<Int64>.makeStream()
    await #expect(throws: CancellationError.self) {
        try await DiskScanner.measureFolder(root, checkpoint: { update in
            await Task.yield()
            stream.yield(update.bytes)
            throw CancellationError()
        }) { update in stream.yield(update.bytes) }
    }
    stream.finish()
    var samples: [Int64] = []
    for await value in events { samples.append(value) }
    #expect(samples.count == 2)
    #expect(samples.first == samples.last)
}
