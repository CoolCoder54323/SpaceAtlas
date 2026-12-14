import Foundation

/// Decide from path strings alone. Probing a library to see if it is readable
/// can itself trigger a macOS privacy prompt.
package enum MediaLibraryPolicy {
    private static let libraryExtension = ".musiclibrary"
    private static let roots: Set<String> = {
        let home = FolderAccess.path(FileManager.default.homeDirectoryForCurrentUser.path)
        return Set([
            "Music", "Library/Music", "Library/Containers/com.apple.Music",
            "Library/Containers/com.apple.iTunes", "Library/Group Containers/group.com.apple.Music",
            "Library/Application Support/com.apple.MediaLibraryService"
        ].map { home + "/" + $0 })
    }()

    /// Recursive scans stop at the boundary. A user-selected scan root is
    /// already inside it, so ordinary subfolders remain available.
    package static func isBoundary(_ path: String) -> Bool {
        let path = FolderAccess.path(path)
        return roots.contains(path) || isLibraryPackage(path)
    }

    /// Hover and background previews must never implicitly enter a library.
    package static func contains(_ url: URL) -> Bool {
        let path = FolderAccess.path(url.standardized.path)
        return roots.contains { FolderAccess.contains($0, path) }
            || path.split(separator: "/").contains(where: isLibraryPackage)
    }

    private static func isLibraryPackage(_ name: some StringProtocol) -> Bool {
        guard name.last == "y" || name.last == "Y" else { return false }
        return name.suffix(libraryExtension.count).lowercased() == libraryExtension
    }
}
