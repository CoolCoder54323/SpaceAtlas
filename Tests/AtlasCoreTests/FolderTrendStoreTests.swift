@testable import AtlasCore
import Foundation
import Testing

struct FolderTrendStoreTests {
    private func sample(_ bytes: Int64, at seconds: Int, path: String = "/Studio", partial: Bool = false) -> FolderSizeRecord {
        FolderSizeRecord(path: path, rootURL: URL(filePath: path, directoryHint: .isDirectory),
                         recordedAt: Date(timeIntervalSince1970: Double(seconds)), allocated: bytes,
                         logical: bytes, files: 1, directories: 1, incomplete: partial)
    }

    @Test func quickRescansPreserveChangesAndCoalesceIdenticalSamples() async throws {
        let store = FolderTrendStore()
        try await store.record(sample(200, at: 0))
        try await store.record(sample(200, at: 10))
        try await store.record(sample(100, at: 20))
        try await store.record(sample(400, at: 30, path: "/Library"))
        let trends = try await store.trends()
        #expect(trends.map(\.id) == ["/Library", "/Studio"])
        #expect(trends.first?.change == nil)
        #expect(trends.last?.history.map(\.allocated) == [200, 100])
        #expect(trends.last?.change == -100)
        try await store.record(sample(100, at: 320))
        #expect(try await store.trends().last?.change == 0)
    }

    @Test func lateSamplesCannotEraseNewerRecordsAndAllNinetyAreVisible() async throws {
        let store = FolderTrendStore()
        for i in 1...91 { try await store.record(sample(Int64(i), at: i)) }
        try await store.record(sample(123, at: 0))
        let trend = try #require(try await store.trends().first)
        #expect(trend.history.count == 90)
        #expect(trend.history.first?.allocated == 2)
        #expect(trend.latest.allocated == 91)
        #expect(trend.change == 1)
    }

    @Test func topFoldersIncludeDeepBranchesAndKeepTrackingAfterCleanup() throws {
        let builder = FolderSizeIndex.Builder()
        let root = builder.directory("/Studio", parent: nil, identity: nil, allocated: 0, complete: true)
        for n in 1...15 {
            _ = builder.directory("/Studio/Project-\(n)", parent: root, identity: nil,
                                  allocated: Int64(n), complete: true)
        }
        let branch = builder.directory("/Studio/Media", parent: root, identity: nil, allocated: 0, complete: true)
        _ = builder.directory("/Studio/Media/Video", parent: branch, identity: nil, allocated: 100, complete: true)
        _ = builder.directory("/Studio/Excluded", parent: root, identity: nil, allocated: 200, complete: false)
        let index = try builder.finish()
        let ranked = index.trendRecords(at: .now, tracking: [])
        #expect(ranked.count == 12)
        #expect(ranked.map(\.allocated).sorted() == Array(Int64(6)...15) + [100, 100])
        let tracked = index.trendRecords(at: .now, tracking: ["/Studio/Project-1", "/Studio/Excluded"])
        #expect(tracked.count == 13)
        #expect(tracked.contains { $0.path == "/Studio/Project-1" && $0.allocated == 1 })
    }

    @Test func incompleteScansCannotReportFalseGrowthOrSavings() async throws {
        let store = FolderTrendStore()
        try await store.record(sample(200, at: 0))
        try await store.record(sample(10, at: 1, partial: true))
        #expect(try await store.trends().first?.change == nil)
        try await store.record(sample(250, at: 2))
        #expect(try await store.trends().first?.change == nil)
    }

    @Test func unreadableHistoryIsNotOverwritten() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "FolderTrends.json")
        let malformed = Data("truncated".utf8)
        try malformed.write(to: file)
        let store = FolderTrendStore(directory: directory)
        await #expect(throws: DecodingError.self) { try await store.record(sample(200, at: 1)) }
        #expect(try Data(contentsOf: file) == malformed)
    }

    @Test func previousCacheFormatRemainsReadableButUnconfirmed() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let data = try JSONEncoder().encode(sample(400, at: 0))
        var legacy = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        legacy.removeValue(forKey: "incomplete")
        try JSONSerialization.data(withJSONObject: [legacy]).write(to: directory.appending(path: "FolderTrends.json"))
        let store = FolderTrendStore(directory: directory)
        try await store.record(sample(500, at: 1))
        let trend = try #require(try await store.trends().first)
        #expect(trend.history.map(\.allocated) == [400, 500])
        #expect(trend.history.map(\.isPartial) == [true, false])
        #expect(trend.change == nil)
        try await store.record(sample(600, at: 2))
        #expect(try await store.trends().first?.change == 100)
    }

    @Test func retentionKeepsMostRecentlyMeasuredPaths() async throws {
        let store = FolderTrendStore()
        for index in 0...256 {
            try await store.record(sample(100, at: index, path: "/Folder-\(index)"))
        }
        let trends = try await store.trends()
        #expect(trends.count == 256)
        #expect(!trends.contains { $0.id == "/Folder-0" })
        #expect(trends.contains { $0.id == "/Folder-256" })
    }
}
