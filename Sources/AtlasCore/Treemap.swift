import CoreGraphics

public enum Treemap {
    public struct Tile {
        public let indices: [Int]
        public let rect: CGRect
        public let isGroup: Bool
    }

    /// Lay out weights in priority order, merging the tail and cramped tiles into one aggregate.
    public static func focused(weights: [Int64], within bounds: CGRect, keeping preferred: [Int] = []) -> [Tile] {
        let positive = weights.indices.filter { weights[$0] > 0 }
        guard !positive.isEmpty, bounds.width > 0, bounds.height > 0 else { return [] }
        let limit = Int(min(9, max(4, bounds.width / 105)))
        var incumbent = Set<Int>()
        var visible: [Int] = []
        for index in preferred where weights.indices.contains(index) && weights[index] > 0 {
            if incumbent.insert(index).inserted { visible.append(index) }
            if visible.count == limit { break }
        }
        for index in positive where !incumbent.contains(index) {
            if visible.count < limit {
                visible.append(index)
            } else if let weakest = visible.indices.min(by: { weights[visible[$0]] < weights[visible[$1]] }),
                      Double(weights[index]) > Double(weights[visible[weakest]]) * 1.28 {
                // A tile near the cutoff stays visible until a clearly larger item can take its place.
                visible[weakest] = index
            }
        }
        let firstShown = Set(visible)
        var otherWeight = positive.filter { !firstShown.contains($0) }.reduce(0) { $0 + weights[$1] }

        while true {
            var displayed = visible.map { weights[$0] }
            if otherWeight > 0 { displayed.append(otherWeight) }
            let layout = rectangles(weights: displayed, within: bounds)
            // Existing tiles get extra room to shrink before moving to Other items.
            let cramped = visible.indices.filter {
                let kept = incumbent.contains(visible[$0])
                return layout[$0].width < (kept ? 83 : 104) || layout[$0].height < (kept ? 44 : 55)
            }
            if visible.count > 1,
               let small = cramped.min(by: { weights[visible[$0]] < weights[visible[$1]] }) {
                otherWeight += weights[visible.remove(at: small)]
                continue
            }
            var tiles = zip(visible, layout).map { Tile(indices: [$0], rect: $1, isGroup: false) }
            if otherWeight > 0, let rect = layout.last {
                let shown = Set(visible)
                tiles.append(Tile(indices: positive.filter { !shown.contains($0) }, rect: rect, isGroup: true))
            }
            return tiles
        }
    }

    /// Keep a readable row of small items under dominant tiles, trading area accuracy for legibility.
    public static func withBottomStrip(weights: [Int64], within bounds: CGRect, keeping preferred: [Int] = []) -> [Tile] {
        let regular = focused(weights: weights, within: bounds, keeping: preferred)
        guard bounds.width >= 240, bounds.height >= 140, regular.count > 1 else { return regular }
        let visibleCount = regular.count { !$0.isGroup }
        guard visibleCount == 1 || regular.contains(where: { $0.isGroup && $0.indices.count > 1 }) else {
            return regular
        }

        let positive = weights.indices.filter { weights[$0] > 0 }.sorted {
            weights[$0] == weights[$1] ? $0 < $1 : weights[$0] > weights[$1]
        }
        let total = positive.reduce(0.0) { $0 + Double(weights[$1]) }
        var mainWeight = 0.0
        for count in 1...min(4, positive.count - 1) {
            mainWeight += Double(weights[positive[count - 1]])
            let tailShare = 1 - mainWeight / total
            guard tailShare <= 0.28 || (visibleCount == 1 && count == 1) else { continue }

            let minStripHeight: CGFloat = 40
            let maxStripHeight = max(minStripHeight, bounds.height * 0.28)
            let stripHeight = min(maxStripHeight, max(minStripHeight, bounds.height * tailShare))
            let (main, strip) = bounds.divided(atDistance: bounds.height - stripHeight, from: .minYEdge)
            let leaders = positive.prefix(count)
            let rects = rectangles(weights: leaders.map { weights[$0] }, within: main)
            guard rects.allSatisfy({ $0.width >= 104 && $0.height >= 55 }) else { continue }

            let tail = positive.dropFirst(count)
            let capacity = Int(min(CGFloat(tail.count), (bounds.width / 64).rounded(.down)))
            let shown = tail.count > capacity ? capacity - 1 : capacity
            var boxes = tail.prefix(shown).map { [$0] }
            if shown < tail.count { boxes.append(Array(tail.dropFirst(shown))) }

            let boxWeights = boxes.map { box in box.reduce(0.0) { $0 + Double(weights[$1]) } }
            let boxTotal = boxWeights.reduce(0, +)
            let minBoxWidth: CGFloat = 52 // Leaves 48 points after the view's tile gutters.
            let flexibleWidth = strip.width - minBoxWidth * CGFloat(boxes.count)
            var x = strip.minX
            var tiles = zip(leaders, rects).map { Tile(indices: [$0], rect: $1, isGroup: false) }
            for i in boxes.indices {
                let end = i == boxes.count - 1 ? strip.maxX : x + minBoxWidth + flexibleWidth * (boxWeights[i] / boxTotal)
                let rect = CGRect(x: x, y: strip.minY, width: end - x, height: strip.height)
                tiles.append(Tile(indices: boxes[i], rect: rect, isGroup: i >= shown))
                x = end
            }
            return tiles
        }
        return regular
    }

    public static func rectangles(weights: [Int64], within bounds: CGRect) -> [CGRect] {
        guard bounds.width > 0, bounds.height > 0 else { return Array(repeating: .zero, count: weights.count) }
        var result = Array(repeating: CGRect.zero, count: weights.count)
        let entries = weights.enumerated().filter { $0.element > 0 }
        var totals = [0.0]
        for entry in entries { totals.append(totals.last! + Double(entry.element)) }

        func layout(_ range: Range<Int>, in bounds: CGRect) {
            guard !range.isEmpty else { return }
            if range.count == 1 {
                result[entries[range.lowerBound].offset] = bounds
                return
            }
            let total = totals[range.upperBound] - totals[range.lowerBound]
            let half = totals[range.lowerBound] + total / 2
            var lower = range.lowerBound + 1
            var upper = range.upperBound - 1
            while lower < upper {
                let mid = (lower + upper) / 2
                if totals[mid] < half { lower = mid + 1 } else { upper = mid }
            }
            if lower > range.lowerBound + 1, abs(totals[lower - 1] - half) < abs(totals[lower] - half) { lower -= 1 }
            let share = (totals[lower] - totals[range.lowerBound]) / total
            let axis: CGRectEdge = bounds.width >= bounds.height ? .minXEdge : .minYEdge
            let (first, rest) = bounds.divided(atDistance: (axis == .minXEdge ? bounds.width : bounds.height) * share, from: axis)
            layout(range.lowerBound..<lower, in: first)
            layout(lower..<range.upperBound, in: rest)
        }
        layout(entries.indices, in: bounds)
        return result
    }
}
