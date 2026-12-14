import AppKit
import SwiftUI
import Testing
@testable import SpaceAtlas

@Test func everyAtlasSceneHasDecodableArtwork() throws {
    for scene in AtlasBackdrop.Scene.allCases {
        let image = try #require(AtlasBackdrop.image(for: scene), "\(scene.rawValue)")
        #expect(image.width >= 1024)
        #expect((image.height > image.width) == (scene == .picker))
    }
}

@MainActor
@Test func renderAtlasScenes() async throws {
    guard let output = ProcessInfo.processInfo.environment["SPACE_ATLAS_RENDER_DIR"] else { return }
    let destination = URL(filePath: output)
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let image = NSBitmapImageRep(cgImage: try #require(AtlasBackdrop.sky))
    try image.representation(using: .png, properties: [:])?.write(to: root.appending(path: "Star Study.png"))
    try Data(repeating: 2, count: 2_140_000).write(to: root.appending(path: "Expedition.zip"))
    try Data(repeating: 3, count: 1_240_000).write(to: root.appending(path: "Observations.csv"))

    func save(_ view: some View, _ name: String) async throws {
        let host = NSHostingView(rootView: view.foregroundStyle(AtlasColor.ivory).environment(\.colorScheme, .dark))
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: .darkAqua)
        window.orderBack(nil)
        defer { window.contentView = nil; window.close() }
        try await Task.sleep(for: .milliseconds(500))
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])?.write(to: destination.appending(path: "\(name).png"))
    }

    let model = AtlasModel()
    let drive = Location(title: "Studio Drive", url: root, icon: "internaldrive", usage: nil)
    model.locationLoader = { ([], [drive]) }
    model.hasPresentedIntro = true
    try await save(CollectionView(model: model), "collection-empty")
    try await save(ScanPicker(model: model, browse: {}), "picker")
    try await save(TrendsView(model: model).frame(width: 940, height: 680), "trends")
    model.start(drive)
    try await waitUntil { model.verified }
    try await save(AtlasScanning(model: model).frame(width: 980, height: 680), "scanning")
    model.select(try #require(model.orderedItems.first))
    try await save(AtlasView(model: model).frame(width: 1120, height: 700), "inspector")
    for index in model.orderedItems { model.stage(index) }
    try await save(CollectionView(model: model), "collection-files")
}
