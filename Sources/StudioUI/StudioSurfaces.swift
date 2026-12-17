import SwiftUI

enum StudioMetrics {
    static let fine: CGFloat = 4
    static let tight: CGFloat = 8
    static let regular: CGFloat = 12
    static let wide: CGFloat = 16
    static let modal: CGFloat = 20
    static let row: CGFloat = 30
    static let control: CGFloat = 34
    static let smallRadius: CGFloat = 8
    static let cardRadius: CGFloat = 12
    static let sidebarWidth: CGFloat = 242
}

enum StudioSurfaceTreatment: String {
    case systemGlass, material, solid

    static func floating(supportsGlass: Bool, reduceTransparency: Bool, highContrast: Bool) -> Self {
        if reduceTransparency || highContrast { return .solid }
        return supportsGlass ? .systemGlass : .material
    }
}

struct StudioFloatingSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.studioDisplayOptions) private var display

    @ViewBuilder func body(content: Content) -> some View {
        let modern: Bool = if #available(macOS 26, *) { true } else { false }
        switch StudioSurfaceTreatment.floating(supportsGlass: modern, reduceTransparency: reduceTransparency || display.reduceTransparency,
                                               highContrast: contrast == .increased || display.highContrast) {
        case .systemGlass:
            if #available(macOS 26, *) {
                content.glassEffect(.regular, in: .capsule)
            } else { legacy(content) }
        case .material:
            legacy(content)
        case .solid:
            content.background(StudioPalette.elevated, in: Capsule())
                .overlay { Capsule().strokeBorder(StudioPalette.edge, lineWidth: 1) }
        }
    }

    private func legacy(_ content: Content) -> some View {
        content.background(.regularMaterial, in: Capsule())
            .overlay { Capsule().strokeBorder(StudioPalette.edge, lineWidth: 0.75) }
    }
}

struct StudioEmptyNotice: View {
    let title: String
    let symbol: String
    var detail: String?
    var warning = false

    var body: some View {
        VStack(spacing: StudioMetrics.tight) {
            Image(systemName: symbol).font(.title3)
                .foregroundStyle(warning ? StudioPalette.warning : StudioPalette.tertiary)
                .accessibilityHidden(true)
            Text(title).font(.callout.weight(.semibold)).foregroundStyle(StudioPalette.primary)
            if let detail {
                Text(detail).font(.caption).foregroundStyle(StudioPalette.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(StudioMetrics.regular)
    }
}

struct StudioSearchField: View {
    let prompt: String
    @Binding var text: String
    var focusSerial: Int = 0
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: StudioMetrics.fine) {
            Image(systemName: "magnifyingglass").foregroundStyle(StudioPalette.tertiary).accessibilityHidden(true)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain).focused($focused)
                .accessibilityLabel(prompt)
                .onExitCommand { if !text.isEmpty { text = "" } else { focused = false } }
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(StudioPalette.tertiary)
                }.buttonStyle(.borderless).help("清除搜索").accessibilityLabel("清除搜索")
            }
        }.padding(.horizontal, StudioMetrics.tight)
            .frame(minHeight: StudioMetrics.row)
            .background(StudioPalette.canvas, in: RoundedRectangle(cornerRadius: StudioMetrics.smallRadius))
            .overlay { RoundedRectangle(cornerRadius: StudioMetrics.smallRadius)
                .strokeBorder(focused ? StudioPalette.focus : StudioPalette.edge, lineWidth: focused ? 1.5 : 0.75) }
            .onAppear { if focusSerial > 0 { focused = true } }
            .onChange(of: focusSerial) { _, _ in focused = true }
    }
}

struct StudioPaneHeader<Controls: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder let controls: () -> Controls

    var body: some View {
        HStack(spacing: StudioMetrics.fine) {
            Label(title, systemImage: symbol).font(.callout.weight(.semibold))
                .lineLimit(1).accessibilityAddTraits(.isHeader)
            Spacer(minLength: StudioMetrics.fine)
            controls()
        }.padding(.horizontal, StudioMetrics.regular)
            .frame(height: StudioMetrics.control)
            .background(StudioPalette.rail)
    }
}

extension View {
    @ViewBuilder func workspaceScrollEdge() -> some View {
        if #available(macOS 26, *) { scrollEdgeEffectStyle(.soft, for: .top) }
        else { self }
    }
}
