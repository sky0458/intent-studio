import Foundation

/// One semantic gap between any pair of adjacent lanes, with two outside
/// edges. The IDs also let the reducer reject a gap from a stale layout pass.
struct StreamLaneGap: Equatable {
    let index: Int
    let leading: UUID?
    let trailing: UUID?

    init(_ index: Int, in order: [UUID]) {
        self.index = index
        leading = order.indices.contains(index - 1) ? order[index - 1] : nil
        trailing = order.indices.contains(index) ? order[index] : nil
    }

    func belongs(to order: [UUID]) -> Bool {
        (0...order.count).contains(index) && self == Self(index, in: order)
    }

    func insertingAfterRemoval(of original: Int) -> Int? {
        let target = original < index ? index - 1 : index
        return target == original ? nil : target
    }

    var title: String {
        if leading == nil { return "在左侧插入" }
        if trailing == nil { return "在右侧插入" }
        return "在此插入"
    }
}

struct StreamInsertionRail: Equatable {
    static let separator = 6.0
    var order: [UUID]
    var widths: [CGFloat]

    struct Slot: Equatable {
        let gap: StreamLaneGap
        let box: CGRect
    }

    /// Layout, highlighting, hit testing and the committed index all come
    /// from these same regions, in the scrolling rail's own coordinates.
    func slots(in bounds: CGRect, visible: CGRect) -> [Slot] {
        let shown = bounds.intersection(visible)
        guard !shown.isEmpty, !order.isEmpty, order.count == widths.count,
              widths.allSatisfy({ $0.isFinite && $0 > 0 }) else { return [] }
        var edges = [bounds.minX]
        var x = bounds.minX
        for (index, width) in widths.enumerated() {
            x += width
            if index + 1 < widths.count {
                edges.append(x + Self.separator / 2)
                x += Self.separator
            } else { edges.append(bounds.maxX) }
        }
        return edges.enumerated().compactMap { index, edge in
            let low: CGFloat
            let high: CGFloat
            if index == 0 {
                low = edge
                high = edge + min((edges[1] - edge) / 2, Self.edgeWidth(widths[0]))
            } else if index == widths.count {
                low = edge - min((edge - edges[index - 1]) / 2, Self.edgeWidth(widths[index - 1]))
                high = edge
            } else {
                // An inner gap belongs to both neighbors. Its visual center
                // is the divider, not either neighbor's independently inset edge.
                let radius = min(75, (edge - edges[index - 1]) / 2, (edges[index + 1] - edge) / 2)
                low = edge - radius
                high = edge + radius
            }
            let box = CGRect(x: low, y: bounds.minY, width: max(0, high - low), height: bounds.height).intersection(shown)
            return box.isEmpty ? nil : Slot(gap: .init(index, in: order), box: box)
        }
    }

    private static func edgeWidth(_ width: CGFloat) -> CGFloat { min(150, max(76, width * 0.34)) }
}
