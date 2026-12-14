import Foundation
import Testing
@testable import AtlasCore

@MainActor
@Test func folderApprovalsSurviveRelaunchAndCanBeForgottenIndependently() throws {
    let suite = "FolderPermissionsTest-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    let documents = root.appending(path: "Documents")
    let downloads = root.appending(path: "Downloads")
    try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let original = FolderPermissions(defaults: defaults)
    try original.approve(documents)
    try original.approve(downloads)
    try original.approve(documents)

    let reopened = FolderPermissions(defaults: try #require(UserDefaults(suiteName: suite)))
    #expect(reopened.approved.count == 2)
    let access = reopened.access(for: root)
    #expect(access.covers(documents.appending(path: "Project")))
    #expect(!access.covers(documents.appending(path: "Project"), within: documents.appending(path: "Project")))
    #expect(access.covers(downloads))
    #expect(!access.covers(root.appending(path: "Documents Archive")))

    reopened.forget(try #require(reopened.approved.first { $0.url.lastPathComponent == "Documents" }).id)
    let saved = FolderPermissions(defaults: defaults).access(for: root)
    #expect(!saved.covers(documents))
    #expect(saved.covers(downloads))
}

@Test func bothWalkersReportAccessDeniedForAnUnreadableChild() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    let child = root.appending(path: "Denied")
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: child.path)
        try? FileManager.default.removeItem(at: root)
    }
    try Data([1]).write(to: child.appending(path: "secret.txt"))
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: child.path)
    let (scanRoot, metadata) = try DiskScanner.scanRoot(root)
    let deniedPath = scanRoot.appending(path: "Denied").path

    let (serialEvents, serialOutput) = AsyncStream<String>.makeStream()
    let serial = try DiskScanner.scanUsingFTS(scanRoot, metadata: metadata, started: .now, shape: .summary,
                                              onAccessDenied: { serialOutput.yield($0) }, progress: { _ in })
    serialOutput.finish()
    let (concurrentEvents, concurrentOutput) = AsyncStream<String>.makeStream()
    let concurrent = try await DiskScanner.scanFolder(root, shouldEnterFolder: nil, onAccessDenied: { concurrentOutput.yield($0) })
    concurrentOutput.finish()

    for (scan, events) in [(serial, serialEvents), (concurrent, concurrentEvents)] {
        var paths: [String] = []
        for await path in events { paths.append(path) }
        #expect(paths == [deniedPath])
        #expect(scan.skipped == 1)
        #expect(scan.files == 0)
    }
}

@Test func protectedFoldersCanBeSkippedByBothWalkers() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    let protected = root.appending(path: "Protected")
    try FileManager.default.createDirectory(at: protected, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try Data(repeating: 1, count: 4096).write(to: protected.appending(path: "private.txt"))
    try Data([1]).write(to: root.appending(path: "visible.txt"))

    let (scanRoot, metadata) = try DiskScanner.scanRoot(root)
    let protectedPath = scanRoot.appending(path: "Protected").path
    let shouldEnter: @Sendable (String) -> Bool = { $0 != protectedPath }
    let serial = try DiskScanner.scanUsingFTS(scanRoot, metadata: metadata, started: .now,
                                              shape: .summary, shouldEnterFolder: shouldEnter, progress: { _ in })
    let concurrent = try await DiskScanner.scanFolder(root, shouldEnterFolder: shouldEnter)
    for scan in [serial, concurrent] {
        let folder = try #require(scan.nodes.first { $0.name == "Protected" })
        #expect(folder.incomplete)
        #expect(folder.logical == 0)
        #expect(scan.skipped == 1)
        #expect(scan.files == 1)
    }
}

@MainActor
@Test func markingFolderAccessibleClearsRequestsAndDenialsForItsSubfolders() {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let child = root.appending(path: "Child", directoryHint: .isDirectory)
    let permissions = FolderPermissions(defaults: UserDefaults(suiteName: UUID().uuidString)!)
    permissions.request(child)
    permissions.recordDenial(at: child)

    permissions.markAccessible(at: root)

    #expect(permissions.requested.isEmpty)
    #expect(permissions.denied.isEmpty)
}

@MainActor
@Test func refreshAccessClearsTrackedDirectoryAfterItBecomesReadable() throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        try? FileManager.default.removeItem(at: root)
    }
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: root.path)

    let permissions = FolderPermissions(defaults: UserDefaults(suiteName: UUID().uuidString)!)
    permissions.recordDenial(at: root)
    let previousRevision = permissions.revision
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)

    #expect(permissions.refreshAccess(recheckingTracked: true))
    #expect(permissions.requested.isEmpty)
    #expect(permissions.denied.isEmpty)
    #expect(permissions.revision > previousRevision)
}

@MainActor
@Test func folderRequirementClassifiesProtectedAndSelectableLocations() {
    let home = FileManager.default.homeDirectoryForCurrentUser
    #expect(FolderPermissions.requirement(for: home.appending(path: "Library/Mail")) == .fullDiskAccess)
    #expect(FolderPermissions.requirement(for: home.appending(path: "Library/Messages")) == .fullDiskAccess)
    #expect(FolderPermissions.requirement(for: URL(filePath: "/.Trash")) == .fullDiskAccess)
    #expect(FolderPermissions.requirement(for: home.appending(path: "Downloads")) == .folderAccess)
    #expect(FolderPermissions.requirement(for: URL.temporaryDirectory.appending(path: UUID().uuidString)) == .folderAccess)
}

@MainActor
@Test func deniedSavedFolderStaysPausedUntilExplicitRetryOrReconnection() throws {
    let suite = "DeniedSavedFolder-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let parent = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let child = parent.appending(path: "Saved", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: parent) }
    let original = FolderPermissions(defaults: defaults)
    try original.approve(child)
    let id = try #require(original.approved.first?.id)
    original.recordDenial(at: child)
    let reopened = FolderPermissions(defaults: defaults)
    reopened.replaceScanIssues(in: parent, skipped: [child], blocked: [])
    #expect(reopened.paused.contains(id))
    #expect(!reopened.access(for: parent).covers(child))
    #expect(reopened.access(for: child).covers(child))
    reopened.markAccessible(at: child)
    #expect(FolderPermissions(defaults: defaults).paused.isEmpty)
    reopened.recordDenial(at: child)
    try reopened.approve(child)
    #expect(reopened.paused.isEmpty)
    #expect(reopened.approved.count == 1)
    #expect(reopened.access(for: parent).covers(child))
}
