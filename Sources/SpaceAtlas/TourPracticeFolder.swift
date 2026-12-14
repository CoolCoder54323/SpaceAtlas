import AtlasCore
import Darwin
import Foundation

/// Own only the two files created here. Never use paths supplied by the map for cleanup.
final class TourPracticeFolder: Sendable {
    private static let samples = [
        "Stardust.txt": Data("A little stardust from the Space Atlas practice folder.\n".utf8),
        "Moonlight.txt": Data("Moonlight from the Space Atlas practice folder.\n".utf8)
    ]
    let scan: ScanResult
    let items: [TrashItem]

    init() throws {
        let folder = URL.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: "Space Atlas Practice \(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        var created: [TrashItem] = []
        do {
            for (name, contents) in Self.samples {
                let url = folder.appending(path: name)
                try contents.write(to: url, options: .withoutOverwriting)
                let listing = try DiskScanner.listFolder(folder)
                guard let index = listing.nodes.firstIndex(where: { $0.name == name && $0.kind == .file }),
                      let item = TrashItem(scan: listing, index: index), item.id == url,
                      item.isValid(), try Data(contentsOf: url) == contents else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                created.append(item)
            }
            let listing = try DiskScanner.listFolder(folder)
            guard listing.nodes[0].children.count == created.count, created.allSatisfy({ $0.isValid() }) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            scan = listing
            items = created
        } catch {
            Self.discard(created, in: folder)
            throw error
        }
    }

    func moveToTrash() throws -> [URL] {
        // Check the whole pair before moving either. Each move also rechecks identity.
        guard items.allSatisfy({ $0.isValid() }) else { throw CocoaError(.fileReadCorruptFile) }
        return try items.compactMap { try $0.moveToTrash() }
    }

    private static func discard(_ items: [TrashItem], in folder: URL) {
        for item in items where item.isValid() { unlink(item.id.path) }
        rmdir(folder.path) // Never remove a nonempty folder or a replacement file.
    }

    func discard() { Self.discard(items, in: scan.rootURL) }
    deinit { discard() }
}

@MainActor
final class TourPractice {
    let folder: TourPracticeFolder
    let map: AtlasModel

    init(folder: TourPracticeFolder) {
        self.folder = folder
        map = AtlasModel(practiceFolder: folder)
    }

    var collectedBoth: Bool {
        Set(map.collection.map(\.id)) == Set(folder.items.map(\.id))
    }
}
