import AtlasCore
import Foundation

struct SunburstLayout {
    static let maximumRings = 4
    private static let minimumSpan = 0.006

    struct Sector: Identifiable {
        enum ID: Hashable {
            case item(Int)
            case folder(Int)
            case remainder(Int?)
            case otherUsed
        }

        let id: ID
        let name: String
        let bytes: Int64
        let start: Double
        let end: Double
        let depth: Int
        let branch: Int?
        var variant = 0
    }

    let measured: Int64
    let otherUsed: Int64
    let total: Int64
    let sectors: [Sector]
    let branches: [Int: Int]

    init(scan: ScanResult, orderedItems: [Int], hierarchy: ScanResult?, metric: SizeMetric, volumeUsed: Int64?) {
        measured = metric.value(scan.nodes[0])
        let reportedUsed = metric == .disk ? volumeUsed : nil
        otherUsed = max(0, (reportedUsed ?? measured) - measured)
        total = measured + otherUsed
        let denominator = Double(max(1, total))
        let hierarchy = hierarchy.flatMap { tree -> ScanResult? in
            let sameRoot = scan.nodes[0].identity.map { tree.nodes[0].identity?.isSameFile(as: $0) == true } ?? false
            return tree.rootURL == scan.rootURL || sameRoot ? tree : nil
        }
        let folders = hierarchy.map { tree in
            Dictionary(tree.nodes[0].children.map { (tree.nodes[$0].name, $0) }, uniquingKeysWith: { first, _ in first })
        } ?? [:]

        var sectors: [Sector] = []
        var branches: [Int: Int] = [:]
        var visibleBytes: Int64 = 0
        for index in orderedItems.prefix(12) {
            let node = scan.nodes[index]
            let bytes = metric.value(node)
            guard Double(bytes) >= denominator * Self.minimumSpan else { break }
            let start = Double(visibleBytes) / denominator
            visibleBytes += bytes
            let branch = branches.count
            branches[index] = branch
            let sector = Sector(id: .item(index), name: node.name, bytes: bytes, start: start,
                                end: Double(visibleBytes) / denominator, depth: 0, branch: branch)
            sectors.append(sector)
            if let hierarchy, let folder = folders[node.name],
               node.identity == hierarchy.nodes[folder].identity,
               bytes == metric.value(hierarchy.nodes[folder]) {
                Self.appendChildren(in: hierarchy, at: folder, of: sector, metric: metric, to: &sectors)
            }
        }
        if visibleBytes < measured {
            sectors.append(Sector(id: .remainder(nil), name: "Other measured items", bytes: measured - visibleBytes,
                                  start: Double(visibleBytes) / denominator, end: Double(measured) / denominator,
                                  depth: 0, branch: nil))
        }
        if otherUsed > 0 {
            sectors.append(Sector(id: .otherUsed, name: "Other used space", bytes: otherUsed,
                                  start: Double(measured) / denominator, end: 1, depth: 0, branch: nil))
        }
        self.sectors = sectors
        self.branches = branches
    }

    private static func appendChildren(in tree: ScanResult, at index: Int, of parent: Sector,
                                       metric: SizeMetric, to sectors: inout [Sector]) {
        let depth = parent.depth + 1
        guard depth < maximumRings else { return }
        let children = tree.nodes[index].children.sorted { left, right in
            let lhs = tree.nodes[left]
            let rhs = tree.nodes[right]
            let lhsBytes = metric.value(lhs)
            let rhsBytes = metric.value(rhs)
            return lhsBytes == rhsBytes ? lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                : lhsBytes > rhsBytes
        }
        let span = parent.end - parent.start
        var assigned: Int64 = 0
        for (position, child) in children.prefix(12).enumerated() {
            let node = tree.nodes[child]
            let bytes = metric.value(node)
            guard bytes <= parent.bytes - assigned,
                  Double(bytes) / Double(parent.bytes) * span >= minimumSpan else { break }
            let sector = Sector(id: .folder(child), name: node.name, bytes: bytes,
                                start: parent.start + Double(assigned) / Double(parent.bytes) * span,
                                end: parent.start + Double(assigned + bytes) / Double(parent.bytes) * span,
                                depth: depth, branch: parent.branch, variant: parent.variant + position + 1)
            sectors.append(sector)
            assigned += bytes
            appendChildren(in: tree, at: child, of: sector, metric: metric, to: &sectors)
        }
        if assigned > 0, assigned < parent.bytes {
            sectors.append(Sector(id: .remainder(index), name: "Files and smaller folders", bytes: parent.bytes - assigned,
                                  start: parent.start + Double(assigned) / Double(parent.bytes) * span, end: parent.end,
                                  depth: depth, branch: nil))
        }
    }
}
