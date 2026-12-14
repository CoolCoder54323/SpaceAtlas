import Foundation

/// A measured directory. Older cache files predate the partial flag.
public struct FolderSizeRecord: Codable, Sendable, Identifiable {
    public let id: UUID
    public let path: String
    public let rootURL: URL
    public let recordedAt: Date
    public let allocated: Int64
    public let logical: Int64
    public let files: Int
    public let directories: Int
    private let incomplete: Bool?
    // Legacy entries without a completeness flag remain readable, but their
    // totals cannot establish a comparison or a point on a size chart.
    public var isPartial: Bool { incomplete != false }

    public init(
        path: String, rootURL: URL, recordedAt: Date = .now,
        allocated: Int64, logical: Int64, files: Int, directories: Int, incomplete: Bool = false
    ) {
        id = UUID()
        self.path = path
        self.rootURL = rootURL
        self.recordedAt = recordedAt
        self.allocated = allocated
        self.logical = logical
        self.files = files
        self.directories = directories
        self.incomplete = incomplete
    }

    public func change(from previous: Self) -> Int64? {
        guard path == previous.path, !isPartial, !previous.isPartial else { return nil }
        return allocated - previous.allocated
    }
}

/// One consistent snapshot for the list and detail view, ordered oldest to newest.
public struct FolderTrend: Identifiable, Sendable {
    public let history: [FolderSizeRecord]
    public let latest: FolderSizeRecord
    public var id: String { latest.path }
    public var change: Int64? { history.dropLast().last.flatMap { latest.change(from: $0) } }

    fileprivate init?(_ history: [FolderSizeRecord]) {
        guard let latest = history.last else { return nil }
        self.history = history
        self.latest = latest
    }
}

public actor FolderTrendStore {
    private let file: URL?
    private var histories: [String: [FolderSizeRecord]] = [:]
    private var loaded = false

    public init(directory: URL? = nil) {
        file = directory?.appending(path: "FolderTrends.json")
    }

    package func record(_ snapshot: FolderSnapshot, index: FolderSizeIndex?) throws {
        try ensureLoaded()
        let scan = snapshot.scan
        guard let root = scan.nodes.first else { return }
        let record = FolderSizeRecord(
            path: FolderAccess.path(scan.rootURL.path), rootURL: scan.rootURL, recordedAt: snapshot.verifiedAt,
            allocated: root.allocated, logical: root.logical, files: scan.files, directories: scan.directories,
            incomplete: root.incomplete || scan.skipped > 0
        )
        let children = index?.trendRecords(at: snapshot.verifiedAt, tracking: histories.keys) ?? []
        try append([record] + children.filter { $0.path != record.path })
    }

    public func record(_ entry: FolderSizeRecord) throws {
        try ensureLoaded()
        try append([entry])
    }

    public func trends() throws -> [FolderTrend] {
        try ensureLoaded()
        return histories.values.compactMap(FolderTrend.init).sorted {
            if $0.latest.allocated == $1.latest.allocated { return $0.id < $1.id }
            return $0.latest.allocated > $1.latest.allocated
        }
    }

    public func history(for path: String) throws -> [FolderSizeRecord] {
        try ensureLoaded()
        return histories[path] ?? []
    }

    private func append(_ batch: [FolderSizeRecord]) throws {
        var next = histories
        for entry in batch {
            var history = next[entry.path] ?? []
            // Coalesce quick repeats only when the measurement hasn't changed.
            if let last = history.last, last.recordedAt <= entry.recordedAt,
               entry.recordedAt.timeIntervalSince(last.recordedAt) < 300,
               last.isPartial == entry.isPartial, last.allocated == entry.allocated, last.logical == entry.logical,
               last.files == entry.files, last.directories == entry.directories {
                history.removeLast()
            }
            history.removeAll { $0.recordedAt == entry.recordedAt }
            history.append(entry)
            history.sort { $0.recordedAt < $1.recordedAt }
            next[entry.path] = Array(history.suffix(90))
        }

        // Bound disk use as different folders enter the rankings across scans.
        if next.count > 256 {
            let ranked = next.values.compactMap(\.last).sorted {
                if $0.recordedAt != $1.recordedAt { return $0.recordedAt > $1.recordedAt }
                if $0.allocated != $1.allocated { return $0.allocated > $1.allocated }
                return $0.path < $1.path
            }
            for old in ranked.dropFirst(256) { next.removeValue(forKey: old.path) }
        }
        if let file {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(next.values.flatMap { $0 }).write(to: file, options: .atomic)
        }
        histories = next
    }

    private func ensureLoaded() throws {
        guard !loaded, let file else { return }
        do {
            let records = try JSONDecoder().decode([FolderSizeRecord].self, from: Data(contentsOf: file))
            guard records.allSatisfy({ $0.allocated >= 0 && $0.logical >= 0 && $0.files >= 0 && $0.directories >= 0 })
            else { throw CocoaError(.fileReadCorruptFile) }
            histories = Dictionary(grouping: records, by: \.path).mapValues { group in
                Array(group.sorted { $0.recordedAt < $1.recordedAt }.suffix(90))
            }
        } catch CocoaError.fileReadNoSuchFile {
            histories = [:]
        }
        loaded = true
    }
}
