import AtlasCore
import SwiftUI

struct OtherItemsList: View {
    // Shared with the tile animation so its surfaces settle under the rows.
    static let footerHeight: CGFloat = 48
    static let rowHeight: CGFloat = 44

    let model: AtlasModel
    let result: ScanResult
    let rows: [Int]
    let selection: Int?
    let metric: SizeMetric
    let activeIndex: (Int) -> Int?
    @FocusState private var focused: Bool
    @State private var viewport = OtherItemsViewport()

    var body: some View {
        let total = rows.reduce(Int64(0)) { $0 + metric.value(result.nodes[$1]) }
        let largest = rows.first.map { metric.value(result.nodes[$0]) } ?? 0
        VStack(spacing: 0) {
            if rows.isEmpty {
                Text("No remaining items in this group")
                    .foregroundStyle(AtlasColor.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: Binding<Int?>(
                    get: { selection.flatMap { rows.contains($0) ? $0 : nil } },
                    set: { if let index = $0.flatMap(activeIndex) { model.select(index) } }
                )) {
                    ForEach(rows.indices, id: \.self) { rank in
                        row(rank: rank, largest: largest, total: total)
                            .background { OtherItemsRowAnchor(viewport: viewport) }
                            .tag(rows[rank])
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .contextMenu(forSelectionType: Int.self) { selected in
                    if let index = selected.first.flatMap(activeIndex) {
                        ItemActions(model: model, index: index)
                    }
                } primaryAction: { selected in
                    if let index = selected.first.flatMap(activeIndex) { model.open(index) }
                }
                .focused($focused)
                .onAppear { focused = true }
                .accessibilityLabel("Other items")
                .accessibilityIdentifier("otherItemsList")
            }
            OtherItemsFooter(viewport: viewport, count: rows.count, total: total)
        }
        .foregroundStyle(AtlasColor.ivory)
    }

    private func row(rank: Int, largest: Int64, total: Int64) -> some View {
        let index = rows[rank]
        let item = result.nodes[index]
        let bytes = metric.value(item)
        let share = Double(bytes) / Double(max(1, total))
        let gradient = AtlasRankGradient.forRank(rank, count: rows.count, share: share)
        let tint = gradient.primaryColor
        return HStack(spacing: 10) {
            FileGlyph(source: FileAppearance(item, url: result.url(for: index)).icon, size: 24)
            Text(item.name).lineLimit(1).truncationMode(.middle)
                .help(item.name)
            Spacer(minLength: 0)
            Text(share > 0 && share < 0.001 ? "<0.1%" : share.formatted(.percent.precision(.fractionLength(1))))
                .font(.system(size: 11)).foregroundStyle(AtlasColor.secondary)
                .help("Share of other items")
            Text(formatBytes(bytes)).frame(width: 90, alignment: .trailing)
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(AtlasColor.secondary)
                .opacity(item.kind == .directory ? 1 : 0)
        }
        .font(.system(size: 13, weight: .medium))
        .monospacedDigit()
        .padding(.horizontal, 13)
        .frame(height: Self.rowHeight - 4)
        .background {
            GeometryReader { proxy in
                let fraction = Double(bytes) / Double(max(1, largest))
                Rectangle().fill(.white.opacity(0.035))
                LinearGradient(colors: [tint.opacity(0.48), tint.opacity(0.16)], startPoint: .leading, endPoint: .trailing)
                    .frame(width: max(3, proxy.size.width * fraction))
                    .overlay(alignment: .leading) { Rectangle().fill(tint).frame(width: 3) }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .frame(height: Self.rowHeight)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct OtherItemsFooter: View {
    let viewport: OtherItemsViewport
    let count: Int
    let total: Int64

    var body: some View {
        let remaining = max(0, count - viewport.visibleEnd)
        HStack(spacing: 10) {
            Image(systemName: "square.stack").foregroundStyle(AtlasColor.gold)
            Text(remaining == 1 ? "1 other item" : "\(remaining.formatted()) other items")
                .monospacedDigit()
                .accessibilityIdentifier("remainingOtherItems")
                .help("Items below the visible rows")
            Spacer()
            Text("\(formatBytes(total)) total").monospacedDigit().foregroundStyle(AtlasColor.gold)
        }
        .font(.system(size: 15, weight: .semibold))
        .padding(.horizontal, 15)
        .frame(height: OtherItemsList.footerHeight)
        .background(AtlasRankGradient.other.primaryColor.opacity(0.75), in: RoundedRectangle(cornerRadius: 6))
    }
}

// A native List can prefetch offscreen cells. Ask its table which rows actually
// intersect the viewport, including the partially visible row at the bottom.
@MainActor
@Observable
final class OtherItemsViewport: NSObject {
    private(set) var visibleEnd = 0
    @ObservationIgnored private weak var table: NSTableView?

    func observe(_ table: NSTableView) {
        guard self.table !== table, let clip = table.enclosingScrollView?.contentView else { return }
        NotificationCenter.default.removeObserver(self)
        self.table = table
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(update),
            name: NSView.boundsDidChangeNotification, object: clip)
        NotificationCenter.default.addObserver(self, selector: #selector(update),
            name: NSView.frameDidChangeNotification, object: table)
        update()
    }

    @objc private func update() {
        Task { @MainActor [weak self] in
            guard let self, let table else { return }
            let end = NSMaxRange(table.rows(in: table.visibleRect))
            if end != visibleEnd { visibleEnd = end }
        }
    }
}

struct OtherItemsRowAnchor: NSViewRepresentable {
    let viewport: OtherItemsViewport

    func makeNSView(context: Context) -> Anchor { Anchor() }

    func updateNSView(_ view: Anchor, context: Context) {
        view.viewport = viewport
        view.connect()
    }

    final class Anchor: NSView {
        weak var viewport: OtherItemsViewport?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            connect()
        }
        func connect() {
            if let table = enclosingScrollView?.documentView as? NSTableView { viewport?.observe(table) }
        }
    }
}
