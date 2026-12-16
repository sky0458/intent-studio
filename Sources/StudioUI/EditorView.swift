import SwiftUI
import StudioCore

struct EditorView: View {
    let item: Intent
    @Environment(StudioSession.self) private var model
    @State private var preview = false
    @State private var inspecting = true

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Label("工作稿", systemImage: "square.and.pencil").font(.headline)
                    if let parent = model.parent { Chip("自 V\(parent.number)") }
                    Spacer()
                    IconButton("复制上下文文本", "doc.on.doc") {
                        if let draft = model.draft { model.copyContext(draft.content) }
                    }
                    IconButton(preview ? "返回编辑" : "预览 Markdown", preview ? "pencil" : "eye") {
                        preview.toggle()
                    }
                    IconButton("切换上下文栏", "sidebar.right") { inspecting.toggle() }
                }.frame(height: 46)
                if preview, let content = model.draft?.content {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            ReadBlock(title: "需求草稿", text: content.draft, markdown: true)
                            Divider()
                            ReadBlock(title: "Prompt", text: content.prompt, markdown: false)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 16)
                    }
                } else {
                    VSplitView {
                        EditingBlock(
                            title: "需求草稿", caption: "Markdown",
                            placeholder: "写下需求、约束、还没想清楚的地方…",
                            text: binding(\.draft), mono: false
                        ).frame(minHeight: 175, idealHeight: 340, maxHeight: .infinity)
                        EditingBlock(
                            title: "Prompt", caption: "保留原文",
                            placeholder: "写下希望交给模型的指令。讨论摘录和决策可在右侧单独记录。",
                            text: binding(\.prompt), mono: true
                        ).frame(minHeight: 138, idealHeight: 211, maxHeight: .infinity)
                    }
                }
            }.padding(.horizontal, 23).padding(.bottom, 12)
            if inspecting, let content = model.draft?.content {
                Divider()
                Inspector(content: content, editable: true)
            }
        }
    }

    private func binding(_ path: WritableKeyPath<Composition, String>) -> Binding<String> {
        Binding(get: { model.draft?.content[keyPath: path] ?? "" }, set: { value in
            guard model.current?.id == item.id else { return }
            model.edit { $0[keyPath: path] = value }
        })
    }
}

private struct EditingBlock: View {
    let title: String
    let caption: String
    let placeholder: String
    @Binding var text: String
    let mono: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text(title).font(.system(size: 16, weight: .semibold))
                Text(caption).foregroundStyle(.tertiary).font(.caption)
                Spacer()
                Text("\(text.count) 字").foregroundStyle(.tertiary).font(.caption.monospacedDigit())
            }.padding(.top, 14)
            TextEditor(text: $text)
                .font(.system(size: mono ? 14 : 15, design: mono ? .monospaced : .default))
                .scrollContentBackground(.hidden).lineSpacing(5).accessibilityLabel(title)
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        Text(placeholder).foregroundStyle(.tertiary).font(.system(size: 14))
                            .padding(.horizontal, 5).padding(.top, 1).allowsHitTesting(false)
                    }
                }
        }.padding(.bottom, 11)
    }
}

struct ReadBlock: View {
    let title: String
    let text: String
    let markdown: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline).foregroundStyle(.secondary)
            if text.isEmpty { Text("未填写").foregroundStyle(.tertiary) }
            else if markdown, text.utf8.count < 200_000 {
                Text(Self.formatted(text)).font(.system(size: 15)).lineSpacing(4).textSelection(.enabled)
            } else {
                Text(verbatim: text)
                    .font(.system(size: 14, design: .monospaced)).lineSpacing(4).textSelection(.enabled)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private static func formatted(_ source: String) -> AttributedString {
        var output = AttributedString()
        var code = false
        for (i, raw) in source.components(separatedBy: "\n").enumerated() {
            if raw.hasPrefix("```") { code.toggle(); continue }
            if i > 0 { output += AttributedString("\n") }
            if code {
                var line = AttributedString(raw)
                line.font = Font.body.monospaced()
                output += line
                continue
            }
            let prefix = ["### ", "## ", "# "].first { raw.hasPrefix($0) } ?? ""
            let clean = String(raw.dropFirst(prefix.count))
            var line = (try? AttributedString(markdown: clean, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                ?? AttributedString(clean)
            if !prefix.isEmpty { line.font = prefix == "# " ? Font.title2.bold() : Font.headline }
            output += line
        }
        return output
    }
}
