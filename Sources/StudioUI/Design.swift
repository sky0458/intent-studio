import SwiftUI
import StudioCore

extension Date {
    var stamp: String {
        formatted(.dateTime.year().month().day().hour().minute())
    }
}

extension View {
    func card(padding amount: CGFloat = 12) -> some View {
        padding(amount)
            .background(StudioPalette.canvas, in: RoundedRectangle(cornerRadius: StudioMetrics.cardRadius))
            .overlay { RoundedRectangle(cornerRadius: StudioMetrics.cardRadius).strokeBorder(StudioPalette.edge, lineWidth: 0.7) }
    }

    func railItem(_ active: Bool) -> some View {
        modifier(StudioNavigationRow(active: active))
    }
}

private struct StudioNavigationRow: ViewModifier {
    let active: Bool
    @State private var hover = false
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.studioDisplayOptions) private var display
    func body(content: Content) -> some View {
        HStack(spacing: StudioMetrics.fine) {
            content
            if active { Image(systemName: "checkmark").font(.caption2.weight(.semibold)).accessibilityHidden(true) }
        }.padding(.horizontal, StudioMetrics.tight).frame(minHeight: StudioMetrics.row)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(active ? StudioPalette.primary : StudioPalette.secondary)
            .background(active ? StudioPalette.selectionWash : hover ? StudioPalette.hover : .clear,
                        in: RoundedRectangle(cornerRadius: StudioMetrics.smallRadius))
            .overlay { if active && (contrast == .increased || display.highContrast) {
                RoundedRectangle(cornerRadius: StudioMetrics.smallRadius)
                    .strokeBorder(StudioPalette.focus, lineWidth: 1)
            } }
            .contentShape(Rectangle()).onHover { hover = $0 }
            .animation(reduceMotion || display.reduceMotion ? nil : .easeOut(duration: 0.10), value: hover)
            .accessibilityAddTraits(active ? .isSelected : [])
    }
}

struct Chip: View {
    let text: String
    var color: Color = StudioPalette.accent

    init(_ text: String, color: Color = StudioPalette.accent) {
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
            Image(systemName: symbol).frame(width: 28, height: 27).contentShape(Rectangle())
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
