import AppKit
import AtlasCore
import SwiftUI
import Testing
@testable import SpaceAtlas

@MainActor
@Test func trendsTrackSubfoldersAcrossScans() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    let project = root.appending(path: "Studio", directoryHint: .isDirectory)
    let video = project.appending(path: "Projects/Video", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: video, withIntermediateDirectories: true)
    let file = video.appending(path: "Draft.mov")
    try Data(repeating: 7, count: 16384).write(to: file)
    let model = AtlasModel(cacheDirectory: root.appending(path: "Cache"),
                           trendStore: FolderTrendStore(directory: root))
    model.hasPresentedIntro = true
    let renderDirectory = ProcessInfo.processInfo.environment["SPACE_ATLAS_RENDER_DIR"]
    model.showTrends = true
    #expect(!model.onOverview && !model.showingMap)
    if let renderDirectory {
        try await renderTrends(model, output: renderDirectory, state: "empty")
    }
    model.scan(url: project)
    #expect(model.showingMap && !model.showTrends)
    try await waitUntil { model.trendRevision == 1 }
    #expect(!model.trendSaveFailed)
    try #require(model.result != nil)
    if let renderDirectory {
        model.showTrends = true
        try await renderTrends(model, output: renderDirectory, state: "first")
        model.showTrends = false
    }
    try Data(repeating: 7, count: 65536).write(to: file)
    model.rescan()
    model.showTrends = true
    try await waitUntil { model.trendRevision == 2 }
    #expect(!model.trendSaveFailed)
    if let renderDirectory {
        try await renderTrends(model, output: renderDirectory, state: "trends")
    }
    let history = try await FolderTrendStore(directory: root).history(for: FolderAccess.path(video.path))
    #expect(history.map(\.logical) == [16384, 65536])
    #expect(history.last?.files == 1)
    #expect(!model.showingMap)
    model.selectLocation(try #require(model.target))
    #expect(model.showingMap && !model.showTrends)
}

@MainActor
private func renderTrends(_ model: AtlasModel, output: String, state: String) async throws {
    for width: CGFloat in [990, 1260] {
        let height: CGFloat = width == 990 ? 650 : 790
        let view = AtlasView(model: model).frame(width: width, height: height).environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled, .fullSizeContentView, .closable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.contentView = host
        window.appearance = NSAppearance(named: .darkAqua)
        window.orderBack(nil)
        defer { window.contentView = nil; window.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(500))
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let path = URL(filePath: output).appending(path: "\(state)-\(Int(width)).png")
        try rep.representation(using: .png, properties: [:])?.write(to: path)
    }
}

@MainActor
@Test func trendBrowserFindsUsableChangesAndKeepsPartialFoldersSearchable() async throws {
    let store = FolderTrendStore()
    func record(_ path: String, _ before: Int64, _ after: Int64, partial: Bool = false) async throws {
        for (index, bytes) in [before, after].enumerated() {
            let url = URL(filePath: path, directoryHint: .isDirectory)
            try await store.record(.init(path: FolderAccess.path(path), rootURL: url,
                recordedAt: Date(timeIntervalSince1970: Double(index * 600)),
                allocated: bytes, logical: bytes, files: 2, directories: 1,
                incomplete: partial && index == 1))
        }
    }
    #expect(TrendsView.initialFolder(in: []) == nil)
    try await record("/System/Volumes/Data", 1_000, 5_000, partial: true)
    let partialOnly = try await store.trends()
    #expect(TrendsView.initialFolder(in: partialOnly)?.id == "/")
    try await record("/Unchanged", 900, 900)
    let unchanged = try await store.trends()
    #expect(TrendsView.initialFolder(in: unchanged)?.id == "/Unchanged")
    try await record("/Work/Assets", 450, 800)
    try await record("/Library/Assets", 500, 100)
    let trends = try await store.trends()
    #expect(TrendsView.initialFolder(in: trends)?.id == "/Work/Assets")
    #expect(TrendsOrder.largest.matches(trends, query: "Macintosh HD").map(\.id) == ["/"])
    #expect(TrendsOrder.largest.matches(trends, query: " work/ASSETS ").map(\.id) == ["/Work/Assets"])
    #expect(TrendsOrder.largest.matches(trends, query: "  Assets").count == 2)
    #expect(TrendsOrder.largest.matches(trends, query: "missing").isEmpty)
}
