import AtlasCore
import Foundation
import Testing
@testable import SpaceAtlas

@MainActor
@Test func returningToAnUnchangedFolderImmediatelyRestoresItsCompletedView() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let child = root.appending(path: "Child")
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try Data([1, 2, 3]).write(to: child.appending(path: "file.bin"))

    let model = AtlasModel()
    model.scan(url: root)
    try await waitUntil { model.verified }
    let checkedAt = try #require(model.lastScannedAt)
    let index = try #require(model.orderedItems.first)
    model.open(index)
    try await waitUntil { model.currentTitle == "Child" && model.verified }

    model.goUp()
    #expect(model.currentURL == root)
    #expect(!model.scanning)
    #expect(model.verified)
    #expect(model.lastScannedAt == checkedAt)
    #expect(model.result?.nodes[0].logical == 3)
}

@MainActor
@Test func returningToAChangedFolderKeepsTheLastScanUntilRescan() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let child = root.appending(path: "Child")
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
    let file = child.appending(path: "file.bin")
    try Data([1, 2, 3]).write(to: file)

    let model = AtlasModel()
    model.scan(url: root)
    try await waitUntil { model.verified }
    let initialScan = try #require(model.lastScannedAt)
    model.open(try #require(model.orderedItems.first))
    try await waitUntil { model.currentTitle == "Child" && model.verified }

    // Write to the existing file without changing the immediate children's names.
    try Data(repeating: 7, count: 8192).write(to: file)
    try await waitUntil { !model.verified }
    model.goUp()
    #expect(model.currentURL == root)
    // The old navigation path started a recursive rescan after a 400 ms delay.
    try await Task.sleep(for: .milliseconds(550))
    #expect(model.result?.nodes[0].logical == 3)
    #expect(model.lastScannedAt == initialScan)
    #expect(!model.verified && !model.scanning)

    model.rescan()
    try await waitUntil { model.verified }
    #expect(model.result?.nodes[0].logical == 8192)
    let refreshedAt = try #require(model.lastScannedAt)
    #expect(refreshedAt != initialScan)
    model.open(try #require(model.orderedItems.first))
    try await waitUntil { model.currentTitle == "Child" && model.verified }
    #expect(model.lastScannedAt == refreshedAt)
    #expect(model.result?.nodes[0].logical == 8192)
}

@MainActor
@Test func openingAnUnvisitedChangedFolderUsesTheIndexWithoutRescanning() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let child = root.appending(path: "Child")
    let nested = child.appending(path: "Nested")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try Data(repeating: 1, count: 8192).write(to: nested.appending(path: "file.bin"))

    let model = AtlasModel()
    model.scan(url: root)
    try await waitUntil { model.verified }
    let initialScan = try #require(model.lastScannedAt)
    let index = try #require(model.orderedItems.first)
    try Data([1, 2, 3]).write(to: child.appending(path: "new.bin"))
    try await waitUntil { !model.verified }

    model.open(index)
    try await waitUntil { model.currentTitle == "Child" && model.lastScannedAt != nil }
    #expect(!model.scanning && !model.finishingScan && !model.verified)
    #expect(model.lastScannedAt == initialScan)
    #expect(model.result?.nodes.first { $0.name == "Nested" }?.logical == 8192)
    #expect(model.result?.nodes.first { $0.name == "new.bin" }?.logical == 3)
}

@MainActor
@Test func firstVisitUsesTheCompletedAncestorScan() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let leaf = root.appending(path: "Child/Nested/Leaf")
    try FileManager.default.createDirectory(at: leaf, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try Data(repeating: 1, count: 8192).write(to: leaf.appending(path: "file.bin"))

    let model = AtlasModel()
    model.scan(url: root)
    try await waitUntil { model.verified }
    let rootScan = try #require(model.lastScannedAt)
    for name in ["Child", "Nested", "Leaf"] {
        model.open(try #require(model.orderedItems.first))
        try await waitUntil { model.currentTitle == name && model.verified }
        #expect(!model.scanning && !model.finishingScan)
        #expect(model.lastScannedAt == rootScan, "Reused totals for \(name)")
        #expect(model.result?.nodes[0].logical == 8192)
        #expect(model.result?.nodes[0].children.count == 1)
    }
}

@MainActor
@Test func openingATileDoesNotInterruptAnActiveScan() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    let child = root.appending(path: "Child")
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try Data([1, 2, 3]).write(to: child.appending(path: "file.bin"))

    let model = AtlasModel()
    model.scan(url: root)
    try await waitUntil { model.verified }
    let index = try #require(model.orderedItems.first)
    model.rescan()
    let activeScan = model.scanID
    model.open(index)
    #expect(model.scanning)
    #expect(model.scanID == activeScan)
    try await waitUntil { model.currentTitle == "Child" && model.verified }
    #expect(model.scanID == activeScan)
    #expect(model.result?.nodes.first?.logical == 3)
}

@MainActor
@Test func firstScanKeepsRunningWhileBrowsingAndUpdatesTheOpenFolder() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    let nested = root.appending(path: "Child/Nested")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try Data(repeating: 7, count: 8192).write(to: nested.appending(path: "file.bin"))

    let model = AtlasModel()
    let gate = AsyncStream<Void>.makeStream()
    defer { gate.continuation.finish() }
    model.beforeScanCompletion = {
        for await _ in gate.stream { break }
    }
    model.scan(url: root)
    let initialScanID = model.scanID
    try await waitUntil { model.scanning && !model.orderedItems.isEmpty }
    model.open(try #require(model.orderedItems.first))
    try await waitUntil { model.currentTitle == "Child" }
    #expect(model.scanning && !model.scanningCurrentFolder && model.showingListing)
    #expect(model.scanID == initialScanID)

    model.goUp()
    #expect(model.currentURL == root && model.scanningCurrentFolder)
    model.open(try #require(model.orderedItems.first))
    try await waitUntil { model.currentTitle == "Child" }
    model.open(try #require(model.orderedItems.first))
    try await waitUntil { model.currentTitle == "Nested" }
    #expect(model.scanning && model.scanID == initialScanID)

    gate.continuation.finish()
    try await waitUntil { model.verified && !model.scanning }
    #expect(model.currentTitle == "Nested")
    #expect(model.result?.nodes.first?.logical == 8192)
    #expect(model.scanID == initialScanID)
    let measuredAt = model.lastScannedAt
    model.go(to: root)
    #expect(model.currentURL == root && model.verified)
    #expect(model.lastScannedAt == measuredAt)
}

@Test func filesystemChangePathsAffectTheirBranchAndAncestors() {
    var changes = FolderChanges()
    changes.record([FolderAccess.path("/Volume/Changed/Nested/")], under: "/Volume")
    #expect(changes.affects("/Volume"))
    #expect(changes.affects("/Volume/Changed"))
    #expect(changes.affects("/Volume/Changed/Nested/Leaf"))
    #expect(!changes.affects("/Volume/Untouched"))

    changes.record(nil, under: "/Volume")
    #expect(changes.affects("/Volume/Untouched"))
}

@MainActor
@Test(arguments: [false, true])
func openingADeepOverviewSectorBuildsItsBreadcrumbs(useAlias: Bool) async throws {
    let fixture = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let root = fixture.appending(path: "Root")
    let nested = root.appending(path: "Child/Leaf")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: fixture) }
    let alias = fixture.appending(path: "Alias")
    if useAlias { try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: root) }
    let chosen = useAlias ? alias : root
    try Data([1, 2, 3]).write(to: nested.appending(path: "file.bin"))
    let model = AtlasModel()
    model.scan(url: chosen)
    try await waitUntil { model.verified && model.overviewHierarchy != nil }
    let original = try #require(model.overviewHierarchy)
    model.openOverviewFolder(try #require(original.nodes.firstIndex { $0.name == "Leaf" }))
    try await waitUntil { model.currentTitle == "Leaf" && model.verified }
    #expect(model.breadcrumbs.map(\.lastPathComponent) == [chosen.lastPathComponent, "Child", "Leaf"])
    #expect(model.result?.nodes[0].logical == 3)
}

@MainActor
@Test func blockedScopeCanBeRetriedWithoutOpeningPermissions() async throws {
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        try? FileManager.default.removeItem(at: folder)
    }
    try Data([1, 2, 3]).write(to: folder.appending(path: "file.bin"))
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.path)

    let model = AtlasModel()
    model.scan(url: folder)
    try await waitUntil { model.blockedScanURL == folder }
    #expect(!model.showPermissions)
    #expect(!model.scanning)
    #expect(!model.verified)

    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    model.rescan()
    try await waitUntil { model.verified }
    #expect(model.blockedScanURL == nil)
    #expect(!model.scanNeedsAccess)
    #expect(model.result?.nodes[0].logical == 3)
}

@MainActor
@Test func partialScanKeepsBlockedChildrenVisibleUntilTheyAreRead() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let child = root.appending(path: "Locked", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: child.path)
        try? FileManager.default.removeItem(at: root)
    }
    try Data([1]).write(to: child.appending(path: "file.bin"))
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: child.path)

    let model = AtlasModel()
    model.scan(url: root)
    try await waitUntil { model.lastScannedAt != nil && !model.scanning }
    #expect(model.scanNeedsAccess)
    #expect(model.blockedScanURL == nil)
    #expect(!model.showPermissions)

    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: child.path)
    model.rescan()
    try await waitUntil { !model.scanning }
    #expect(!model.scanNeedsAccess)
    #expect(model.result?.nodes[0].logical == 1)
}

@MainActor
func waitUntil(_ condition: () -> Bool) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(8))
    while !condition(), clock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
    }
    try #require(condition())
}
