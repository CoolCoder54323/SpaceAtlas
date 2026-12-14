import AppKit
import SwiftUI
import Testing
@testable import SpaceAtlas

@MainActor @Test func renderAtlasMap() async throws {
    guard let output = ProcessInfo.processInfo.environment["SPACE_ATLAS_RENDER_DIR"] else { return }
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    let chain = ["Library","Containers","com.studio.archive","Data"]
    var scope = root
    for name in chain {
        scope = scope.appending(path:name,directoryHint:.isDirectory)
        try FileManager.default.createDirectory(at:scope,withIntermediateDirectories:true)
        try Data(repeating:3,count:200000).write(to:scope.deletingLastPathComponent().appending(path:"index.db"))
    }
    for (name,kb) in [("Projects",9200),("Documents",4800),("Audio",2400),("Renders",1300),("Fonts",800),("Images",620),("Plugins",510),("Temp",240),("Archive",120)] {
        let url = scope.appending(path:name,directoryHint:.isDirectory)
        for part in ["Northstar","Winter","Summer"] {
            let child = url.appending(path:part,directoryHint:.isDirectory)
            try FileManager.default.createDirectory(at:child,withIntermediateDirectories:true)
            try Data(repeating:5,count:kb*333).write(to:child.appending(path:"Example.mov"))
        }
    }
    let model = AtlasModel()
    let location = Location(title: "Home", url: root, icon: "house", usage: nil)
    let places = [location,
                  Location(title: "Downloads", url: root.appending(path: "Downloads"), icon: "arrow.down.circle", usage: nil),
                  Location(title: "Applications", url: root.appending(path: "Applications"), icon: "square.grid.2x2", usage: nil)]
    // Keep host disk statistics out of the synthetic documentation capture.
    let drive = Location(title: "Studio Drive", url: root.deletingLastPathComponent(), icon: "internaldrive", usage: nil)
    model.locationLoader = { (places, [drive]) }
    await model.loadLocations()
    model.hasPresentedIntro = true
    model.start(location)
    try await waitUntil { model.verified }
    for name in chain {
        let idx = try #require(model.orderedItems.first { model.result?.nodes[$0].name == name })
        model.open(idx)
        try await waitUntil { model.currentTitle == name && model.verified }
    }
    func findStage(_ view:NSView) -> StageTransitionHost? {
        if let stage = view as? StageTransitionHost { return stage }
        for sub in view.subviews { if let stage = findStage(sub) {return stage} }
        return nil
    }
    for width in [990,1260] {
        let height:CGFloat = width == 990 ? 650 : 790
        let view = AtlasView(model:model).frame(width:CGFloat(width),height:height).environment(\.colorScheme,.dark)
        let host = NSHostingView(rootView:view)
        host.frame = NSRect(x:0,y:0,width:CGFloat(width),height:height)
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
        try await Task.sleep(for:.milliseconds(880))
        let stage = try #require(findStage(host))
        func save(_ v:NSView,_ name:String) throws {
            v.layoutSubtreeIfNeeded()
            let rep = try #require(v.bitmapImageRepForCachingDisplay(in:v.bounds))
            v.cacheDisplay(in:v.bounds,to:rep)
            let path = URL(filePath: output).appending(path: "\(name)-\(width).png")
            try rep.representation(using: .png, properties: [:])?.write(to: path)
            if name == "map", width == 990 {
                let cover = URL(filePath: output).appending(path: "treemap.jpg")
                try rep.representation(using: .jpeg, properties: [.compressionFactor: 0.90])?.write(to: cover)
            }
        }
        try save(host,"map")
        let tile = try #require(stage.contentContainer.sublayers?.first)
        let point = stage.convert(NSPoint(x:tile.frame.midX,y:tile.frame.midY),to:nil)
        stage.mouseMoved(with:try #require(NSEvent.mouseEvent(with:.mouseMoved,location:point,modifierFlags:[],timestamp:0,windowNumber:0,context:nil,eventNumber:0,clickCount:0,pressure:0)))
        try await waitUntil { stage.subviews.contains { $0 is TilePreviewHost } }
        try await Task.sleep(for:.milliseconds(200))
        try save(host,"spot")
        try save(try #require(stage.subviews.first { $0 is TilePreviewHost }),"card")
        stage.mouseDown(with: try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point,
            modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
        try await waitUntil { stage.subviews.contains { ($0 as? TilePreviewHost)?.isSpotlight == false } }
        try await Task.sleep(for: .milliseconds(650))
        try save(host, "preview")
        for item in model.orderedItems.prefix(3) { model.stage(item) }
        model.showCollection = true
        try await Task.sleep(for: .milliseconds(650))
        try save(host, "collection")
        model.showCollection = false
        try await Task.sleep(for: .milliseconds(550))
        model.collection.removeAll()
        model.selection = nil
        model.showingWelcome = true
        try await Task.sleep(for: .milliseconds(620))
        try save(host, "context")
        model.showingWelcome = false
    }
}
