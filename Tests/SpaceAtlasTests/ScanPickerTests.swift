import AppKit
import SwiftUI
import Testing
@testable import SpaceAtlas

@Suite(.serialized)
@MainActor
struct ScanPickerTests {
    private static let hostWindow: NSWindow = {
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 1000, height: 680),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        return window
    }()

    @Test func scanPickerDefaultsToVolumesAndAllowsClickingTabsAndCancel() async throws {
        let model = AtlasModel()
        let places = [
            Location(title: "Home", url: URL(filePath: "/Users/test"), icon: "house", usage: nil),
        ]
        let volumeURL = URL.temporaryDirectory.appending(path: "VolumeFixture-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: volumeURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: volumeURL) }
        let volumes = [
            Location(title: "Test Volume", url: volumeURL, icon: "internaldrive", usage: nil),
        ]
        model.places = places
        model.volumes = volumes
        model.locationLoader = { (places, volumes) }
        model.showPicker = true

        let window = Self.hostWindow
        window.contentView = NSHostingView(rootView: AtlasView(model: model))

        #expect(await waitUntil { window.attachedSheet != nil })
        let sheet = try #require(window.attachedSheet)
        let sheetView = try #require(sheet.contentView)

        #expect(await waitUntil {
            firstView(of: NSTextField.self, in: sheetView) != nil
                && cancelRect(in: sheetView) != nil
                && tabRects(in: sheetView).count == 3
        })

        let textField = try #require(firstView(of: NSTextField.self, in: sheetView))
        #expect(textField.placeholderString == "Filter volumes")

        let tabs = tabRects(in: sheetView)
        #expect(tabs.count == 3)
        // Volumes is the 1st tab; clicking the 2nd (Places) and 3rd (Applications, on the right side) must work.
        try await clickSwiftUIButton(rectInWindow: tabs[2], in: sheet)
        #expect(await waitUntil { textField.placeholderString == "Filter applications" })

        try await clickSwiftUIButton(rectInWindow: tabs[1], in: sheet)
        #expect(await waitUntil { textField.placeholderString == "Filter places" })

        try await clickSwiftUIButton(rectInWindow: tabs[0], in: sheet)
        #expect(await waitUntil { textField.placeholderString == "Filter volumes" })

        // Verify clicking Cancel (on the right side of the left pane) dismisses the picker.
        let cancelTarget = try #require(cancelRect(in: sheetView))
        try await clickSwiftUIButton(rectInWindow: cancelTarget, in: sheet)
        #expect(await waitUntil { !model.showPicker && window.attachedSheet == nil })
        #expect(!model.showPicker)
    }

    @Test func scanPickerDismissesOnEscapeWhenFilterIsFocused() async throws {
        let model = AtlasModel()
        model.locationLoader = { ([], []) }
        model.showPicker = true

        let window = Self.hostWindow
        window.contentView = NSHostingView(rootView: AtlasView(model: model))

        #expect(await waitUntil { window.attachedSheet != nil })
        let sheet = try #require(window.attachedSheet)
        let sheetView = try #require(sheet.contentView)
        #expect(await waitUntil { firstView(of: NSTextField.self, in: sheetView) != nil })

        let escDown = try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: sheet.windowNumber,
            context: nil,
            characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false,
            keyCode: 53
        ))
        sheet.sendEvent(escDown)
        #expect(await waitUntil { !model.showPicker && window.attachedSheet == nil })
        #expect(!model.showPicker)
    }

    @Test func scanPickerSelectsAndStartsVolumeScan() async throws {
        let volumeURL = URL.temporaryDirectory.appending(path: "VolumeScan-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: volumeURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: volumeURL) }
        try Data([1, 2, 3]).write(to: volumeURL.appending(path: "file.bin"))

        let model = AtlasModel()
        let volumes = [
            Location(title: "Test Volume", url: volumeURL, icon: "internaldrive", usage: nil),
        ]
        model.volumes = volumes
        model.locationLoader = { ([], volumes) }
        model.showPicker = true

        let window = Self.hostWindow
        window.contentView = NSHostingView(rootView: AtlasView(model: model))

        #expect(await waitUntil { window.attachedSheet != nil })
        let sheet = try #require(window.attachedSheet)
        let sheetView = try #require(sheet.contentView)

        #expect(await waitUntil { volumeRowRect(in: sheetView) != nil })

        // Click the volume row on its right side (previously overlapped by AtlasBackdrop) and then click Scan.
        let row = try #require(volumeRowRect(in: sheetView))
        let rightSideOfRow = NSRect(x: row.maxX - 30, y: row.minY, width: 20, height: row.height)
        try await clickSwiftUIButton(rectInWindow: rightSideOfRow, in: sheet)

        #expect(await waitUntil { scanButtonRect(in: sheetView) != nil })
        let scanRect = try #require(scanButtonRect(in: sheetView))
        try await clickSwiftUIButton(rectInWindow: scanRect, in: sheet)

        #expect(await waitUntil { !model.showPicker && window.attachedSheet == nil })
        #expect(model.target?.url == volumeURL)
        model.cancel()
    }
}

@MainActor
private func clickSwiftUIButton(rectInWindow: NSRect, in window: NSWindow) async throws {
    let point = NSPoint(x: rectInWindow.midX, y: rectInWindow.midY)
    let down = try #require(NSEvent.mouseEvent(
        with: .leftMouseDown,
        location: point,
        modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber,
        context: nil,
        eventNumber: 1,
        clickCount: 1,
        pressure: 1
    ))
    let up = try #require(NSEvent.mouseEvent(
        with: .leftMouseUp,
        location: point,
        modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime + 0.01,
        windowNumber: window.windowNumber,
        context: nil,
        eventNumber: 2,
        clickCount: 1,
        pressure: 0
    ))
    window.sendEvent(down)
    window.sendEvent(up)
    try await Task.sleep(for: .milliseconds(50))
}

@MainActor
private func waitUntil(timeout: Duration = .seconds(3), _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while !condition(), ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
}

@MainActor
private func firstView<T: NSView>(of type: T.Type, in root: NSView) -> T? {
    if let match = root as? T { return match }
    for subview in root.subviews {
        if let match = firstView(of: type, in: subview) { return match }
    }
    return nil
}

@MainActor
private func viewRects(in root: NSView, matchingClass substring: String) -> [NSRect] {
    var rects: [NSRect] = []
    func collect(_ view: NSView) {
        if String(describing: type(of: view)).contains(substring) {
            rects.append(view.convert(view.bounds, to: nil))
        }
        for subview in view.subviews { collect(subview) }
    }
    collect(root)
    return rects
}

@MainActor
private func tabRects(in sheetView: NSView) -> [NSRect] {
    let candidates = viewRects(in: sheetView, matchingClass: "KeyViewProxy")
        .filter { $0.width > 100 && $0.height < 40 && $0.midY > sheetView.bounds.height * 0.6 }
    guard let topMidY = candidates.map(\.midY).max() else { return [] }
    return candidates.filter { abs($0.midY - topMidY) < 2 }.sorted { $0.minX < $1.minX }
}

@MainActor
private func volumeRowRect(in sheetView: NSView) -> NSRect? {
    let tabsTop = tabRects(in: sheetView).first?.minY ?? sheetView.bounds.height
    return viewRects(in: sheetView, matchingClass: "KeyViewProxy")
        .filter { $0.width > 300 && $0.midY < tabsTop - 40 && $0.midY > 80 }
        .max { $0.midY < $1.midY }
}

@MainActor
private func cancelRect(in sheetView: NSView) -> NSRect? {
    viewRects(in: sheetView, matchingClass: "KeyViewProxy")
        .first { $0.maxX <= 446 && $0.midX > 300 && $0.midY < 80 }
}

@MainActor
private func scanButtonRect(in sheetView: NSView) -> NSRect? {
    viewRects(in: sheetView, matchingClass: "FocusRingView")
        .first { $0.minX > 446 && $0.midY < 80 }
}
