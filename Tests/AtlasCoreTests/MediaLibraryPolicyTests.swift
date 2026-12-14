@testable import AtlasCore
import Darwin
import Foundation
import Testing

@Test func mediaLibraryBoundariesRespectHomeAndDataVolumeAliases() {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    for prefix in [home, "/System/Volumes/Data" + home] {
        #expect(MediaLibraryPolicy.isBoundary(prefix + "/Music/"))
        #expect(MediaLibraryPolicy.isBoundary(prefix + "/Library/Containers/com.apple.Music"))
        #expect(MediaLibraryPolicy.contains(URL(filePath: prefix + "/Music/Recordings", directoryHint: .isDirectory)))
        #expect(!MediaLibraryPolicy.isBoundary(prefix + "/Music/Recordings"))
        #expect(!MediaLibraryPolicy.isBoundary(prefix + "/Music Videos"))
        #expect(!MediaLibraryPolicy.isBoundary(prefix + "/Downloads/Music"))
    }
}

@Test func recursiveScansAndHoverSkipMusicPackagesButExplicitScansStillWork() async throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appending(path: UUID().uuidString)
    let packageURL = root.appending(path: "Custom.MusicLibrary")
    try manager.createDirectory(at: packageURL, withIntermediateDirectories: true)
    defer { try? manager.removeItem(at: root) }
    try Data("private".utf8).write(to: packageURL.appending(path: "Library.db"))
    try Data("public".utf8).write(to: root.appending(path: "other.txt"))

    let serial = try DiskScanner.scan(root)
    let concurrent = try await DiskScanner.scanConcurrently(root)
    let summary = try await DiskScanner.measureFolder(root, shouldEnterFolder: { _ in true }).scan
    for result in [serial, concurrent, summary] {
        #expect(result.files == 1)
        #expect(result.skipped == 1)
        #expect(result.nodes[0].incomplete)
        #expect(result.nodes[0].logical == 6)
        let library = try #require(result.nodes.first { $0.name == packageURL.lastPathComponent })
        #expect(library.incomplete && library.children.isEmpty)
    }
    let identity = try #require(serial.nodes.first { $0.name == packageURL.lastPathComponent }?.identity)
    #expect(throws: ScanFailure.self) { try DiskScanner.previewFolder(packageURL, expectedDirectory: identity) }
    let explicit = try DiskScanner.scan(packageURL)
    #expect(explicit.files == 1)
    #expect(explicit.nodes[0].logical == 7)
}
