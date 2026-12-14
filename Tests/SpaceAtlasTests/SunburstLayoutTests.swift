@testable import AtlasCore
import Foundation
@testable import SpaceAtlas
import Testing

@Test func sunburstKeepsChildAnglesInsideTheirParentAndAccountsForRemainders() throws {
    let root = URL(fileURLWithPath: "/tmp/SunburstFixture")
    let shallow = ScanResult(rootURL: root, nodes: [
        ScanNode(name: "Fixture", kind: .directory, parent: nil, identity: nil,
                 allocated: 200, logical: 150, children: [1, 2, 3]),
        ScanNode(name: "Parent", kind: .directory, parent: 0, identity: nil, allocated: 150, logical: 120),
        ScanNode(name: "File", kind: .file, parent: 0, identity: nil, allocated: 48, logical: 29),
        ScanNode(name: "Tiny", kind: .file, parent: 0, identity: nil, allocated: 1, logical: 1),
    ], files: 3, directories: 3, skipped: 0, duration: 0)
    let hierarchy = ScanResult(rootURL: root, nodes: [
        ScanNode(name: "Fixture", kind: .directory, parent: nil, identity: nil,
                 allocated: 200, logical: 150, children: [1]),
        ScanNode(name: "Parent", kind: .directory, parent: 0, identity: nil,
                 allocated: 150, logical: 120, children: [2]),
        ScanNode(name: "Nested", kind: .directory, parent: 1, identity: nil,
                 allocated: 100, logical: 80),
    ], files: 3, directories: 3, skipped: 0, duration: 0)

    let layout = SunburstLayout(scan: shallow, orderedItems: [1, 2, 3],
                                hierarchy: hierarchy, metric: .disk, volumeUsed: 250)
    let parent = try #require(layout.sectors.first { $0.id == .item(1) })
    let nested = try #require(layout.sectors.first { $0.id == .folder(2) })
    let remainder = try #require(layout.sectors.first { $0.id == .remainder(1) })
    #expect(layout.total == 250)
    #expect(layout.measured == 200)
    #expect(layout.otherUsed == 50)
    #expect(parent.end == 0.6)
    #expect(nested.start == parent.start)
    #expect(abs(nested.end - 0.4) < 1e-12)
    #expect(nested.depth == 1)
    #expect(remainder.bytes == 50)
    #expect(remainder.start == nested.end)
    #expect(remainder.end == parent.end)
    #expect(layout.sectors.first { $0.id == .remainder(nil) }?.bytes == 2)

    let logical = SunburstLayout(scan: shallow, orderedItems: [1, 2, 3],
                                 hierarchy: hierarchy, metric: .logical, volumeUsed: 250)
    #expect(logical.total == 150)
    #expect(logical.otherUsed == 0)

    let lowerReportedUsage = SunburstLayout(scan: shallow, orderedItems: [1, 2, 3],
                                            hierarchy: nil, metric: .disk, volumeUsed: 180)
    #expect(lowerReportedUsage.total == 200)
    #expect(lowerReportedUsage.otherUsed == 0)
}
