import Darwin
import CryptoKit
import Foundation

/// A previous view of one folder. A snapshot loaded from disk needs live verification.
public struct FolderSnapshot: Codable, Sendable {
    public let scan: ScanResult
    public let verifiedAt: Date
    let volumeUUID: String?

    public init(scan: ScanResult, verifiedAt: Date = .now) {
        self.scan = scan
        self.verifiedAt = verifiedAt
        volumeUUID = Self.volumeUUID(at: scan.rootURL)
    }

    fileprivate func belongs(to root: URL, metadata: stat) -> Bool {
        scan.rootURL.path == root.path && volumeUUID == Self.volumeUUID(at: root)
            && scan.nodes.first?.identity?.identifiesDirectory(metadata) == true
            && scan.nodes.first?.kind == .directory
            && scan.nodes.first?.children == Array(scan.nodes.indices.dropFirst())
            && scan.nodes.dropFirst().allSatisfy {
                $0.parent == 0 && $0.children.isEmpty && !$0.name.isEmpty && $0.name != "." && $0.name != ".."
                    && !$0.name.contains("/") && !$0.name.contains("\0")
            }
    }

    private static func volumeUUID(at url: URL) -> String? {
        try? url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
    }
}

public actor FolderScanCache {
    private let directory: URL
    private let encoder: PropertyListEncoder

    public init(directory: URL) {
        self.directory = directory
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        self.encoder = encoder
    }

    public func load(_ url: URL, expectedDirectory: FileIdentity? = nil) -> FolderSnapshot? {
        guard let (root, metadata) = try? DiskScanner.scanRoot(url, expectedDirectory: expectedDirectory),
              let data = try? Data(contentsOf: file(for: root)),
              let snapshot = try? PropertyListDecoder().decode(FolderSnapshot.self, from: data),
              snapshot.belongs(to: root, metadata: metadata)
        else { return nil }
        return snapshot
    }

    public func save(_ snapshot: FolderSnapshot) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try encoder.encode(snapshot).write(to: file(for: snapshot.scan.rootURL), options: .atomic)
    }

    private func file(for root: URL) -> URL {
        let key = SHA256.hash(data: Data(root.path.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: key).appendingPathExtension("plist")
    }
}
