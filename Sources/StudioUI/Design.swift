import SwiftUI
import StudioCore

extension MaterialVersion.Kind {
    var symbol: String {
        switch self {
        case .text: "doc.text"
        case .image: "photo"
        case .pdf: "doc.richtext"
        case .file: "paperclip"
        }
    }
}

extension Date {
    var stamp: String {
        formatted(.dateTime.year().month().day().hour().minute())
    }
}

extension Color {
    static let canvas = Color(nsColor: .textBackgroundColor)
    static let rail = Color(nsColor: .windowBackgroundColor)
    static let stroke = Color.secondary.opacity(0.20)
    static let mist = Color.secondary.opacity(0.065)
    static let brand = Color.indigo
}

extension View {
    func card(padding amount: CGFloat = 12) -> some View {
        padding(amount)
            .background(Color.canvas, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Color.stroke, lineWidth: 0.7) }
    }

    func railItem(_ active: Bool) -> some View {
        padding(.vertical, 8).padding(.horizontal, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(active ? Color.primary : .secondary)
            .background(active ? Color.brand.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
    }
}

struct Chip: View {
    let text: String
    var color: Color = .brand

    init(_ text: String, color: Color = .brand) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Text(text).font(.caption.weight(.medium)).foregroundStyle(color)
            .lineLimit(1).padding(.horizontal, 7).padding(.vertical, 3)
            .background(color.opacity(0.11), in: Capsule())
    }
}

struct IconButton: View {
    let name: String
    let symbol: String
    let action: () -> Void

    init(_ name: String, _ symbol: String, action: @escaping () -> Void) {
        self.name = name
        self.symbol = symbol
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.borderless).help(name).accessibilityLabel(name)
    }
}

struct Heading: View {
    let label: String
    let count: Int
    var body: some View {
        HStack(spacing: 7) {
            Text(label).font(.headline)
            Text("\(count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
}

extension Decision.Status {
    var color: Color {
        switch self {
        case .accepted: .green
        case .pending: .orange
        case .declined: .secondary
        }
    }
}

extension Match.Kind {
    var symbol: String {
        switch self {
        case .material: "paperclip"
        case .draft: "doc"
        case .revision: "clock"
        case .handoff: "arrow.up.document"
        case .receipt: "arrow.down.document"
        }
    }
}
