import AtlasCore
import Foundation
import Testing
@testable import SpaceAtlas

@MainActor
struct LocationSelectionTests {
    private let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    private var cacheDirectory: URL { root.appending(path: "Cache") }

    private func folder(_ name: String) throws -> Location {
        let url = root.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return Location(title: name, url: url, icon: "folder", usage: nil)
    }

    @Test func cachedSwitchKeepsTheMapUntilTheNewFolderIsReady() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try folder("First")
        let saved = try folder("Saved")
        try Data([0]).write(to: first.url.appending(path: "old"))
        try Data([1]).write(to: saved.url.appending(path: "A"))
        try Data([1, 2]).write(to: saved.url.appending(path: "B"))
        let snapshot = FolderSnapshot(scan: try await DiskScanner.scanFolder(saved.url))
        try await FolderScanCache(directory: cacheDirectory).save(snapshot)

        let model = AtlasModel(cacheDirectory: cacheDirectory)
        model.metric = .logical
        model.start(first)
        try await waitUntil { model.verified }
        let oldSelection = try #require(model.orderedItems.first)
        model.select(oldSelection)
        model.selectLocation(saved)
        // This is the state SwiftUI can render while the disk read is pending.
        #expect(model.pendingLocationID == saved.id)
        #expect(model.target == first)
        #expect(model.currentURL == first.url)
        #expect(model.presentedURL == first.url)
        #expect(model.result?.nodes[oldSelection].name == "old")
        #expect(model.selection == oldSelection)
        #expect(model.verified && !model.awaitingFirstScan)

        try await waitUntil { model.pendingLocationID == nil }
        #expect(model.target == saved)
        #expect(model.currentURL == saved.url)
        #expect(model.presentedURL == saved.url)
        #expect(model.showingPreviousResult && !model.awaitingFirstScan)
        #expect(!model.scanning && !model.verified)
        #expect(model.selection == nil)
        let result = try #require(model.result)
        #expect(model.orderedItems.map { result.nodes[$0].name } == ["B", "A"])
    }

    @Test func uncachedDestinationOffersStartScanOnlyAfterLookup() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AtlasModel(cacheDirectory: cacheDirectory)
        let first = try folder("First")
        let last = try folder("Last")
        model.selectLocation(first)
        model.selectLocation(last)
        #expect(model.pendingLocationID == last.id)
        #expect(model.onOverview && !model.awaitingFirstScan)
        try await waitUntil { model.pendingLocationID == nil }
        #expect(model.target == last)
        #expect(model.awaitingFirstScan && !model.scanning)
        #expect(model.result == nil && model.orderedItems.isEmpty)
        model.startScan()
        #expect(!model.awaitingFirstScan)
        try await waitUntil { model.verified }
        #expect(model.presentedURL == last.url)
    }

    @Test func reselectingCurrentLocationPreservesScanAndVerifiedMap() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AtlasModel(cacheDirectory: cacheDirectory)
        let current = try folder("Current")
        let other = try folder("Other")
        model.start(current)
        let scanID = model.scanID
        model.selectLocation(current)
        #expect(model.scanID == scanID && model.scanning)
        try await waitUntil { model.verified }
        let checkedAt = model.lastScannedAt
        model.selectLocation(other)
        model.selectLocation(current)
        #expect(model.pendingLocationID == nil)
        #expect(model.scanID == scanID)
        #expect(model.verified && !model.awaitingFirstScan)
        #expect(model.lastScannedAt == checkedAt)
    }

    @Test func explicitScanAndFolderNavigationSupersedePendingLocations() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AtlasModel(cacheDirectory: cacheDirectory)
        let current = try folder("Current")
        let other = try folder("Other")
        _ = try folder("Current/Child")
        model.selectLocation(other)
        model.start(current)
        #expect(model.pendingLocationID == nil)
        try await waitUntil { model.verified }
        model.selectLocation(other)
        model.open(try #require(model.orderedItems.first))
        #expect(model.pendingLocationID == nil)
        try await waitUntil { model.currentTitle == "Child" && model.verified }
        #expect(model.target == current)
    }
}
