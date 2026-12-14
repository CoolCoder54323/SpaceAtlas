import Darwin
import Foundation
import Observation

package final class FolderAccess: Sendable {
    private let urls: [URL]
    private let paths: [String]

    fileprivate init(_ urls: [URL], scopedURLs: [URL]) {
        self.urls = scopedURLs
        paths = urls.map { Self.path($0.path) }
    }

    package static func temporarySelection(_ url: URL) -> FolderAccess {
        let started = url.startAccessingSecurityScopedResource()
        return FolderAccess([url], scopedURLs: started ? [url] : [])
    }

    deinit {
        for url in urls { url.stopAccessingSecurityScopedResource() }
    }

    package func covers(_ url: URL, within boundary: URL? = nil) -> Bool {
        let destination = Self.path(url.standardizedFileURL.path)
        let boundaryPath = boundary.map { Self.path($0.path) }
        return paths.contains { path in
            Self.contains(path, destination) && (boundaryPath.map { Self.contains($0, path) } ?? true)
        }
    }

    package static func path(_ rawPath: String) -> String {
        // Directory-level FSEvents may include a trailing slash.
        let path = rawPath != "/" && rawPath.hasSuffix("/") ? String(rawPath.dropLast()) : rawPath
        // Mounted Data volume paths and their startup-volume firmlinks refer to the same folders.
        let dataVolume = "/System/Volumes/Data"
        if path == dataVolume { return "/" }
        let local = path.hasPrefix(dataVolume + "/") ? String(path.dropFirst(dataVolume.count)) : path
        // Foundation can return either spelling for these system symlinks.
        if local.hasPrefix("/private/") {
            for alias in ["/private/etc", "/private/tmp", "/private/var"] where contains(alias, local) {
                return String(local.dropFirst("/private".count))
            }
        }
        return local
    }

    package static func contains(_ folder: String, _ path: String) -> Bool {
        folder == "/" || path == folder || path.hasPrefix(folder + "/")
    }
}

@MainActor
@Observable
package final class FolderPermissions {
    package enum AccessRequirement: Equatable, Sendable {
        case fullDiskAccess
        case folderAccess
    }

    package struct Approval: Codable, Identifiable {
        package let id: UUID
        package fileprivate(set) var url: URL
        fileprivate var bookmark: Data
        // Older records always used security-scoped bookmarks.
        fileprivate var ordinary: Bool?
        package var locationOnly: Bool { ordinary == true }

        fileprivate func resolve(stale: inout Bool) throws -> URL {
            var options: URL.BookmarkResolutionOptions = [.withoutUI, .withoutMounting]
            if !locationOnly { options.insert(.withSecurityScope) }
            return try URL(resolvingBookmarkData: bookmark, options: options,
                           relativeTo: nil, bookmarkDataIsStale: &stale)
        }
    }

    private let defaults: UserDefaults
    private let fullDiskAccessProbe: @MainActor () -> Bool
    private let retryKey = "SavedFolderDenials.v1"
    package private(set) var paused: Set<UUID> = [] {
        didSet {
            guard paused != oldValue else { return }
            defaults.set(paused.map(\.uuidString), forKey: retryKey)
            revision += 1
        }
    }
    private let key = "ApprovedFolders.v1"
    package private(set) var approved: [Approval]
    package private(set) var requested: Set<URL> = []
    package private(set) var denied: Set<URL> = []
    package private(set) var unavailable: Set<UUID> = []
    package private(set) var revision = 0
    package private(set) var hasFullDiskAccess: Bool

    package init(defaults: UserDefaults = .standard,
                 fullDiskAccessProbe: @escaping @MainActor () -> Bool = FolderPermissions.probeFullDiskAccess) {
        self.defaults = defaults
        self.fullDiskAccessProbe = fullDiskAccessProbe
        approved = defaults.data(forKey: key).flatMap { try? PropertyListDecoder().decode([Approval].self, from: $0) } ?? []
        hasFullDiskAccess = fullDiskAccessProbe()
        paused = Set((defaults.stringArray(forKey: retryKey) ?? []).compactMap(UUID.init(uuidString:)))
            .intersection(approved.map(\.id))
    }

    nonisolated package static func requirement(for url: URL) -> AccessRequirement {
        let path = FolderAccess.path(url.standardizedFileURL.path)
        let home = FolderAccess.path(FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path)
        let protectedPaths = [
            "Library/Mail", "Library/Messages", "Library/Safari", "Library/Calendars",
            "Library/Contacts", "Library/Cookies", "Library/Group Containers",
            "Library/Containers", "Library/Application Support/com.apple.TCC", ".Trash"
        ].map { FolderAccess.path(URL(filePath: home).appending(path: $0).path) }
        let protectedSystemPaths = [
            "/.Trash", "/.Trashes", "/Library/Application Support/com.apple.TCC",
            "/System/Volumes/Data/.MobileBackups", "/Volumes/.timemachine"
        ]

        if protectedPaths.contains(where: { FolderAccess.contains($0, path) }) ||
            protectedSystemPaths.contains(where: { FolderAccess.contains($0, path) }) {
            return .fullDiskAccess
        }

        // Time Machine destinations are usually mounted as Backups.backupdb or Backups of ….
        if path.contains("/Backups.backupdb/") || path.hasSuffix("/Backups.backupdb") ||
            path.contains("/Backups of ") || path.contains("/.MobileBackups/") ||
            path.hasSuffix("/.MobileBackups") || path.contains("/.timemachine/") {
            return .fullDiskAccess
        }
        return .folderAccess
    }

    /// Use only for known, non-prompting directories or to recheck already tracked paths.
    package static func isReadableDirectory(_ url: URL) -> Bool {
        let descriptor = open(url.standardizedFileURL.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        close(descriptor)
        return true
    }

    /// Test one protected file without reading its contents. Access to an individual
    /// app folder (such as Mail) alone should not turn on the full-disk indicator.
    package static func probeFullDiskAccess() -> Bool {
        let protectedFile = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/com.apple.TCC/TCC.db")
        let descriptor = open(protectedFile.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { return false }
        close(descriptor)
        return true
    }

    package func approve(_ url: URL) throws {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        // The non-sandboxed build can retain a location when ScopedBookmarksAgent
        // is unavailable. This does not confer a macOS privacy grant.
        let scoped = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        let bookmark = try scoped ?? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        let directory = url.standardizedFileURL
        let path = FolderAccess.path(directory.path)
        let previous = approved.first { FolderAccess.path($0.url.path) == path }
        let approval = Approval(id: previous?.id ?? UUID(), url: directory, bookmark: bookmark, ordinary: scoped == nil)
        var updated = approved.filter { $0.id != approval.id }
        updated.append(approval)
        try save(updated)
        unavailable.remove(approval.id)
        paused.remove(approval.id)
        denied = denied.filter { !FolderAccess.contains(path, $0.path) }
        markAccessible(at: url)
    }

    package func forget(_ id: UUID) {
        try? save(approved.filter { $0.id != id })
        unavailable.remove(id)
        paused.remove(id)
    }

    package func request(_ url: URL) {
        requested.insert(requestURL(url))
    }

    package func recordDenial(at url: URL) {
        let directory = requestURL(url)
        requested.insert(directory)
        denied.insert(directory)
        if let saved = approved.first(where: { FolderAccess.path($0.url.path) == directory.path }) {
            paused.insert(saved.id)
        }
    }

    package func markAccessible(at url: URL) {
        let accessiblePath = FolderAccess.path(url.standardizedFileURL.path)
        // A successful parent scan says nothing about a skipped child.
        for saved in approved where FolderAccess.path(saved.url.path) == accessiblePath {
            paused.remove(saved.id)
        }
        requested = requested.filter { !FolderAccess.contains(accessiblePath, FolderAccess.path($0.path)) }
        denied = denied.filter { !FolderAccess.contains(accessiblePath, FolderAccess.path($0.path)) }
    }

    /// Replace findings only after a scan completes; opening a parent does not prove its children were readable.
    package func replaceScanIssues(in scope: URL, skipped: Set<URL>, blocked: Set<URL>) {
        markAccessible(at: scope)
        for url in skipped { request(url) }
        for url in blocked { recordDenial(at: url) }
    }

    @discardableResult
    package func refreshAccess(recheckingTracked: Bool = true) -> Bool {
        let previousHasFullDiskAccess = hasFullDiskAccess
        let previousRequested = requested
        let previousDenied = denied
        let previousUnavailable = unavailable
        hasFullDiskAccess = fullDiskAccessProbe()

        if recheckingTracked {
            let tracked = requested.union(denied)
            let readablePaths = tracked.compactMap { url in
                !MediaLibraryPolicy.contains(url) && Self.isReadableDirectory(url) ? FolderAccess.path(url.standardizedFileURL.path) : nil
            }
            requested = requested.filter { url in
                let path = FolderAccess.path(url.standardizedFileURL.path)
                return !readablePaths.contains { FolderAccess.contains($0, path) }
            }
            denied = denied.filter { url in
                let path = FolderAccess.path(url.standardizedFileURL.path)
                return !readablePaths.contains { FolderAccess.contains($0, path) }
            }

            for approval in approved where unavailable.contains(approval.id) {
                var stale = false
                guard let resolved = try? approval.resolve(stale: &stale) else { continue }
                let started = resolved.startAccessingSecurityScopedResource()
                defer { if started { resolved.stopAccessingSecurityScopedResource() } }
                guard started || approval.locationOnly else { continue }
                unavailable.remove(approval.id)
                if !MediaLibraryPolicy.contains(resolved), Self.isReadableDirectory(resolved) { markAccessible(at: resolved) }
            }
        }

        let changed = previousHasFullDiskAccess != hasFullDiskAccess || previousRequested != requested ||
            previousDenied != denied || previousUnavailable != unavailable
        if changed { revision += 1 }
        return changed
    }

    package func dismissRequests() {
        requested.removeAll()
        denied.removeAll()
    }

    package func access(for scope: URL) -> FolderAccess {
        let scopePath = FolderAccess.path(scope.standardizedFileURL.path)
        var updated = approved
        var urls: [URL] = []
        var scopedURLs: [URL] = []
        for index in approved.indices {
            let approval = approved[index]
            let path = FolderAccess.path(approval.url.path)
            guard FolderAccess.contains(path, scopePath) || FolderAccess.contains(scopePath, path) else { continue }

            var stale = false
            // An old saved Music folder must not trigger a prompt during a drive scan.
            if !FolderAccess.contains(path, scopePath),
               paused.contains(approval.id) || MediaLibraryPolicy.contains(approval.url) { continue }
            guard let url = try? approval.resolve(stale: &stale) else {
                unavailable.insert(approval.id)
                continue
            }
            let started = url.startAccessingSecurityScopedResource()
            guard started || approval.locationOnly else {
                unavailable.insert(approval.id)
                continue
            }
            if started { scopedURLs.append(url) }
            if stale, let bookmark = try? url.bookmarkData(options: approval.locationOnly ? [] : .withSecurityScope,
                                                           includingResourceValuesForKeys: nil, relativeTo: nil) {
                updated[index].bookmark = bookmark
            }
            updated[index].url = url.standardizedFileURL
            unavailable.remove(approval.id)
            urls.append(url)
        }
        if updated.map(\.url) != approved.map(\.url) || updated.map(\.bookmark) != approved.map(\.bookmark) {
            try? save(updated)
        }
        return FolderAccess(urls, scopedURLs: scopedURLs)
    }

    private func requestURL(_ url: URL) -> URL {
        URL(filePath: FolderAccess.path(url.standardizedFileURL.path), directoryHint: .isDirectory)
    }

    private func save(_ approvals: [Approval]) throws {
        let data = try PropertyListEncoder().encode(approvals)
        defaults.set(data, forKey: key)
        approved = approvals
        revision += 1
    }
}
