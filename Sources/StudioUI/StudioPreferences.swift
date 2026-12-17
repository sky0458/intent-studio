import AppKit
import StudioCore
import SwiftUI

public struct IntentStudioPreferences: View {
    private let theme: ThemeManager
    @AppStorage("IntentStudio.ImageDefaultSize") private var size = AttachmentDisplayMode.medium.rawValue
    public init(theme: ThemeManager) { self.theme = theme }

    public var body: some View {
        Form {
            Section {
                HStack(spacing: StudioMetrics.regular) {
                    ForEach(StudioAppearance.allCases) { mode in
                        Button { theme.select(mode) } label: {
                            StudioAppearanceTile(mode: mode, selected: theme.mode == mode)
                        }.buttonStyle(.plain)
                            .accessibilityLabel(mode.title)
                            .accessibilityValue(theme.mode == mode ? "已选择" : "")
                            .accessibilityHint(mode.detail)
                    }
                }.padding(.vertical, StudioMetrics.fine)
                Text("外观影响这个应用的工作台、编辑器和窗口。跟随系统会随 Mac 自动切换。")
                    .font(.caption).foregroundStyle(StudioPalette.secondary)
            } header: {
                Label("外观", systemImage: "paintbrush").accessibilityAddTraits(.isHeader)
            }

            Section {
                Picker("默认图片尺寸", selection: $size) {
                    Text("大 · 100%").tag(AttachmentDisplayMode.large.rawValue)
                    Text("中 · 65%").tag(AttachmentDisplayMode.medium.rawValue)
                    Text("小 · 30%").tag(AttachmentDisplayMode.small.rawValue)
                    Text("仅标题").tag(AttachmentDisplayMode.title.rawValue)
                }
                Text("已有图片单独设置的尺寸不变。主题和展示设置都不写入 Markdown。")
                    .font(.caption).foregroundStyle(StudioPalette.secondary)
            } header: {
                Label("附件", systemImage: "paperclip")
            }
        }.formStyle(.grouped)
            .frame(minWidth: 480, idealWidth: 510, minHeight: 325)
            .modifier(StudioThemeScope(manager: theme))
    }
}

private struct StudioAppearanceTile: View {
    let mode: StudioAppearance
    let selected: Bool
    var body: some View {
        VStack(spacing: StudioMetrics.tight) {
            HStack(spacing: 0) {
                if mode != .dark { sample(dark: false) }
                if mode != .light { sample(dark: true) }
            }
            .frame(height: 55).clipShape(RoundedRectangle(cornerRadius: StudioMetrics.smallRadius))
            .accessibilityHidden(true)
            Label(mode.title, systemImage: selected ? "checkmark.circle.fill" : mode.symbol)
                .font(.callout.weight(selected ? .semibold : .regular))
                .lineLimit(1).foregroundStyle(selected ? StudioPalette.accent : StudioPalette.primary)
        }.padding(StudioMetrics.tight).frame(maxWidth: .infinity)
            .background(selected ? StudioPalette.selectionWash : StudioPalette.canvas,
                        in: RoundedRectangle(cornerRadius: StudioMetrics.cardRadius))
            .overlay { RoundedRectangle(cornerRadius: StudioMetrics.cardRadius)
                .strokeBorder(selected ? StudioPalette.focus : StudioPalette.edge, lineWidth: selected ? 1.5 : 0.75) }
    }
    private func sample(dark: Bool) -> some View {
        let palette = samplePalette(dark: dark)
        return HStack(spacing: 0) {
            Rectangle().fill(palette.rail).frame(width: 14)
            VStack(alignment: .leading, spacing: 4) {
                Capsule().fill(palette.ink).frame(width: 17, height: 2)
                Capsule().fill(palette.ink.opacity(0.55)).frame(width: 11, height: 2)
                RoundedRectangle(cornerRadius: 3).fill(StudioPalette.accent.opacity(0.39)).frame(width: 15, height: 9)
            }.frame(maxWidth: .infinity, maxHeight: .infinity).background(palette.canvas)
        }
    }
    private func samplePalette(dark: Bool) -> (canvas: Color, rail: Color, ink: Color) {
        var values = (StudioPalette.canvas, StudioPalette.rail, StudioPalette.primary)
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            values = (Color(nsColor: NSColor.textBackgroundColor.usingColorSpace(.deviceRGB) ?? .textBackgroundColor),
                      Color(nsColor: NSColor.controlBackgroundColor.usingColorSpace(.deviceRGB) ?? .controlBackgroundColor),
                      Color(nsColor: NSColor.labelColor.usingColorSpace(.deviceRGB) ?? .labelColor))
        }
        return values
    }
}

public struct StudioAbout: View {
    let theme: ThemeManager
    public init(theme: ThemeManager) { self.theme = theme }

    public var body: some View {
        VStack(spacing: StudioMetrics.regular) {
            Image(nsImage: NSApplication.shared.applicationIconImage).resizable().interpolation(.high)
                .frame(width: 78, height: 78).accessibilityHidden(true)
            VStack(spacing: StudioMetrics.fine) {
                Text("Intent Studio").font(.title.bold())
                Text("版本 \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "开发版")"
                     + (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String).map { "（\($0)）" }.orEmpty)
                    .foregroundStyle(StudioPalette.secondary).font(.callout.monospacedDigit())
            }
            Text("由真实本地文件组成的需求与 Prompt 工作台。").font(.callout)
            Label("本地保存 · 无网络依赖", systemImage: "lock.shield")
                .font(.caption).foregroundStyle(StudioPalette.secondary)
            if let url = URL(string: "https://github.com/sky0458/intent-studio") {
                Link("查看项目与许可证", destination: url)
            }
        }.padding(StudioMetrics.modal * 2)
            .frame(minWidth: 370, minHeight: 285)
            .modifier(StudioThemeScope(manager: theme))
    }
}

private extension Optional where Wrapped == String {
    var orEmpty: String { self ?? "" }
}
