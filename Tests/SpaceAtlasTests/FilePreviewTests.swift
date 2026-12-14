import AppKit
import AtlasCore
import QuickLookUI
import SwiftUI
import Testing
@testable import SpaceAtlas

@MainActor
@Test func filePreviewUsesScanShareAndRejectsReplacements() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appending(path: "Example.WBFS")
    try Data(repeating: 1, count: 3000).write(to: file)
    try Data(repeating: 2, count: 1000).write(to: root.appending(path: "Other.bin"))

    let model = AtlasModel()
    model.metric = .logical
    model.scan(url: root)
    try await waitUntil { model.verified }
    let index = try #require(model.orderedItems.first { model.result?.nodes[$0].name == file.lastPathComponent })
    model.open(index)
    let item = try #require(model.preview)
    #expect(!item.prefersQuickLook)
    #expect(item.kind == "Wii disc image")
    #expect(item.share == 0.75)
    #expect(item.candidate(in: model)?.id == file.standardizedFileURL)

    model.metric = .disk
    model.open(index)
    let disk = try #require(model.preview)
    #expect(disk.folderBytes == model.result?.nodes[0].allocated)
    let details = try #require(await item.loadDetails())
    #expect(details.logical == 3000)
    #expect(details.allocated == model.result?.nodes[index].allocated)
    #expect(disk.countedBytes == details.allocated)
    try Data([3]).write(to: file, options: .atomic)
    #expect(await disk.loadDetails() == nil)
    model.rescan()
    try await waitUntil { model.verified }
    #expect(disk.candidate(in: model) == nil)
}

@MainActor
@Test func filePreviewReservesFullViewerForTextAndPlayback() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    for name in ["a.pdf", "b.txt", "c.png", "d.mov", "e.mp3", "f.docx", "unknown.testdata", "plain"] {
        try Data().write(to: root.appending(path: name))
    }
    let model = AtlasModel()
    model.metric = .logical
    model.scan(url: root)
    try await waitUntil { model.verified }
    for index in model.orderedItems {
        model.open(index)
        let item = try #require(model.preview)
        let name = item.url.lastPathComponent
        #expect(item.prefersQuickLook == ["b.txt", "d.mov", "e.mp3"].contains(name), "\(name)")
        #expect(item.share == nil)
    }
}

@MainActor
@Test func renderFilePreview() async throws {
    guard let output = ProcessInfo.processInfo.environment["SPACE_ATLAS_RENDER_DIR"] else { return }
    let root = URL(filePath: output).appending(path: "Sample-" + UUID().uuidString.prefix(8), directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appending(path: "Games", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    try Data(repeating: 1, count: 4_000_000).write(
        to: folder.appending(path: "Mario Kart Wii (Europe, Australia) (En,Fr,De,Es,It).wbfs"))
    try Data(repeating: 0, count: 1_500_000).write(to: folder.appending(path: "Other.bin"))
    try "A plain text preview".write(to: folder.appending(path: "Notes.txt"), atomically: true, encoding: .utf8)
    let sky = try #require(AtlasBackdrop.sky)
    let image = NSBitmapImageRep(cgImage: sky)
    try image.representation(using: .png, properties: [:])?.write(to: folder.appending(path: "Night Sky.png"))
    let cover = ImageRenderer(content: VStack(alignment: .leading, spacing: 12) {
        Text("THE NIGHT SKY").font(.system(size: 18, weight: .semibold)).tracking(4)
        Text("Field Notes").font(.system(size: 62, design: .serif))
        Image(decorative: sky, scale: 1).resizable().scaledToFill().frame(width: 492, height: 490).clipped()
        Text("Winter     /     Volume 1").font(.system(size: 21, design: .serif))
    }.foregroundStyle(AtlasColor.canvas).frame(width: 612, height: 792).background(.white))
    let document = folder.appending(path: "Field Notes.pdf")
    var page = CGRect(x: 0, y: 0, width: 612, height: 792)
    let pdf = try #require(CGContext(document as CFURL, mediaBox: &page, nil))
    pdf.beginPDFPage(nil)
    cover.render { _, draw in draw(pdf) }
    pdf.endPDFPage()
    pdf.closePDF()
    let model = AtlasModel()
    try await Task.sleep(for: .milliseconds(400))
    func render(_ item: PreviewItem, ext: String) async throws {
        let host = NSHostingView(rootView: FilePreview(item: item, model: model))
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: .darkAqua)
        window.orderBack(nil)
        defer { window.contentView = nil; window.close() }
        try await Task.sleep(for: .milliseconds(600))
        host.layoutSubtreeIfNeeded()
        func containsQuickLook(_ view: NSView) -> Bool {
            view is QLPreviewView || view.subviews.contains { containsQuickLook($0) }
        }
        #expect(containsQuickLook(host) == (ext == "txt"))
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])?.write(
            to: URL(filePath: output).appending(path: "file-preview-\(ext).png"))
        if ext == "pdf" || ext == "png" {
            // Both fixtures have a blue illustration with gold stars. Detect blank pages
            // and generic document icons even if Quick Look reports successful rendering.
            let illustration = (15...35).flatMap { x in
                (40...60).compactMap { y in
                    rep.colorAt(x: rep.pixelsWide * x / 100, y: rep.pixelsHigh * y / 100)?.usingColorSpace(.sRGB)
                }
            }
            #expect(illustration.contains { $0.redComponent > 0.8 && $0.blueComponent < 0.65 })
            #expect(illustration.contains { $0.blueComponent - $0.redComponent > 0.3 })
        }
        if ext == "pdf" {
            let point = host.convert(NSPoint(x: 210, y: host.bounds.midY), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                window.sendEvent(event)
            }
            try await waitUntil { containsQuickLook(host) }
        }
        if ext == "txt" {
            func picker(_ view: NSView) -> NSSegmentedControl? {
                if let control = view as? NSSegmentedControl { return control }
                for child in view.subviews {
                    if let control = picker(child) { return control }
                }
                return nil
            }
            let tabs = try #require(picker(host))
            for segment in [0, 1] {
                tabs.selectedSegment = segment
                tabs.sendAction(tabs.action, to: tabs.target)
                try await waitUntil { containsQuickLook(host) == (segment == 1) }
            }
        }
    }

    model.scan(url: root)
    try await waitUntil { model.verified }
    let folderIndex = try #require(model.orderedItems.first)
    model.showPreview(for: folderIndex)
    let folderItem = try #require(model.preview)
    #expect(folderItem.isDirectory)
    try await render(folderItem, ext: "folder")
    model.preview = nil
    model.open(folderIndex)
    try await waitUntil { model.currentURL == folder && model.verified }
    for ext in ["wbfs", "pdf", "png", "txt"] {
        let index = try #require(model.orderedItems.first { model.result?.url(for: $0).pathExtension == ext })
        model.open(index)
        try await render(try #require(model.preview), ext: ext)
    }
}
