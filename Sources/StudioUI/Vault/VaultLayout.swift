import SwiftUI

enum EditorDirection: String, CaseIterable, Codable, Identifiable {
    case stacked, sideBySide
    var id: Self { self }
    var label: String { self == .stacked ? "上下" : "左右" }
    var symbol: String { self == .stacked ? "rectangle.split.1x2" : "rectangle.split.2x1" }
    var minimum: CGFloat { self == .stacked ? 145 : 226 }
    func extent(of size: CGSize) -> CGFloat { self == .stacked ? size.height : size.width }
}

struct VaultLayoutPreferences: Codable, Equatable {
    var direction: EditorDirection = .stacked
    var horizontal = 0.52
    var vertical = 0.55

    var fraction: Double { direction == .stacked ? vertical : horizontal }

    mutating func setFraction(_ value: Double) {
        guard value.isFinite else { return }
        let percent = min(0.80, max(0.20, value))
        if direction == .stacked { vertical = percent } else { horizontal = percent }
    }

    init() {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        direction = (try? values.decode(EditorDirection.self, forKey: .direction)) ?? .stacked
        for direction in EditorDirection.allCases {
            let key: CodingKeys = direction == .stacked ? .vertical : .horizontal
            let fallback = direction == .stacked ? 0.55 : 0.52
            let raw = (try? values.decode(Double.self, forKey: key)) ?? fallback
            let sane = raw.isFinite ? min(0.80, max(0.20, raw)) : fallback
            if direction == .stacked { vertical = sane } else { horizontal = sane }
        }
    }
}

struct DualEditorLayout: Layout {
    static let divider: CGFloat = 9
    let direction: EditorDirection
    let fraction: Double

    /// Geometry alone changes with direction: the same two editor views remain mounted.
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 670, height: 500))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        for (view, rect) in zip(subviews, regions(in: bounds)) {
            view.place(at: rect.origin, anchor: .topLeading, proposal: ProposedViewSize(rect.size))
        }
    }

    func regions(in bounds: CGRect) -> [CGRect] {
        let length = direction.extent(of: bounds.size)
        let gap = min(length, Self.divider)
        let available = max(0, length - gap)
        let edge = min(available * 0.5, direction.minimum)
        let preferred = fraction.isFinite ? fraction : 0.5
        let first = min(available - edge, max(edge, available * preferred)).rounded(.down)
        let second = max(0, available - first)
        if direction == .stacked {
            return [CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: first),
                    CGRect(x: bounds.minX, y: bounds.minY + first, width: bounds.width, height: gap),
                    CGRect(x: bounds.minX, y: bounds.minY + first + gap, width: bounds.width, height: second)]
        }
        return [CGRect(x: bounds.minX, y: bounds.minY, width: first, height: bounds.height),
                CGRect(x: bounds.minX + first, y: bounds.minY, width: gap, height: bounds.height),
                CGRect(x: bounds.minX + first + gap, y: bounds.minY, width: second, height: bounds.height)]
    }

    func fraction(at offset: CGFloat, in size: CGSize) -> Double {
        let available = max(1, direction.extent(of: size) - Self.divider)
        let edge = min(available * 0.5, direction.minimum)
        return min(available - edge, max(edge, offset - Self.divider / 2)) / available
    }
}
