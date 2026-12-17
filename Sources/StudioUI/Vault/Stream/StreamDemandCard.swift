import AppKit
import StudioCore
import SwiftUI

struct StreamDemandCard: View {
    let entry: VaultStreamEntry
    let stream: IntentStreamModel
    let rename: () -> Void
    @State private var versionsOpen = false
    @State private var materialsOpen = false
    @State private var restoring: PromptReading?
    private var current: Bool { stream.activeID == entry.id }
    private var editing: Bool { stream.mountedID == entry.id }
    private var model: VaultSession { stream.documents }
    private var preview: PromptReading? { editing ? model.preview : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: StudioMetrics.tight) {
            header
            if editing {
                activeControls
                LiveMarkdownEditor(part: stream.part, history: preview)
                    .frame(height: 315)
                    .background(StudioPalette.canvas)
                    .clipShape(RoundedRectangle(cornerRadius: StudioMetrics.smallRadius))
                    .overlay { RoundedRectangle(cornerRadius: StudioMetrics.smallRadius).strokeBorder(StudioPalette.edge, lineWidth: 0.75).allowsHitTesting(false) }
            } else {
                Button {
                    Task { await stream.activate(entry) }
                } label: {
                    VStack(alignment: .leading, spacing: StudioMetrics.fine) {
                        Label("Prompt 工作稿", systemImage: "text.bubble").font(.caption.weight(.semibold)).foregroundStyle(StudioPalette.secondary)
                        StreamMarkdownExcerpt(source: stream.previews[entry.id] ?? "")
                    }.frame(maxWidth: .infinity, minHeight: 62, alignment: .topLeading)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).help("在这一需求节点内编辑 Prompt")
                    .accessibilityIdentifier("intent-stream-edit-" + entry.id)
                    .task(id: entry.modified) { await stream.requestExcerpt(entry) }
            }
        }
        .padding(StudioMetrics.regular)
        .background(StudioPalette.canvas, in: RoundedRectangle(cornerRadius: StudioMetrics.cardRadius))
        .overlay { RoundedRectangle(cornerRadius: StudioMetrics.cardRadius)
            .strokeBorder(editing ? StudioPalette.accent.opacity(0.48) : StudioPalette.edge, lineWidth: editing ? 1 : 0.75)
            .allowsHitTesting(false) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("intent-stream-card-" + entry.id)
        .onChange(of: model.materialReveal) { _, reveal in if current, reveal != nil { materialsOpen = true } }
        .onChange(of: current) { _, current in if !current { materialsOpen = false; versionsOpen = false } }
        .confirmationDialog("用这个版本继续编辑？",
                            isPresented: Binding(get: { restoring != nil }, set: { if !$0 { restoring = nil } }),
                            titleVisibility: .visible, presenting: restoring) { item in
            Button("替换当前工作稿") { Task { await stream.restore(item, entry: entry) } }
            Button("取消", role: .cancel) {}
        } message: { item in Text("以 V\(item.version.number) 的原文替换工作稿，不改动任何已保存版本。") }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: StudioMetrics.tight) {
            VStack(alignment: .leading, spacing: StudioMetrics.fine) {
                HStack(spacing: StudioMetrics.fine) {
                    Chip(entry.demand.project)
                    Text(entry.modified, format: .dateTime.hour().minute())
                        .font(.caption.monospacedDigit()).foregroundStyle(StudioPalette.secondary)
                        .accessibilityLabel("最后修改时间")
                }
                Text(entry.demand.name).font(.headline).lineLimit(2).accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 5)
            Button {
                Task {
                    if await stream.activate(entry, mount: false) { versionsOpen.toggle() }
                }
            } label: { Label("版本", systemImage: "clock.arrow.circlepath") }.controlSize(.small)
                .help("显示最近五个 Prompt 版本，可继续查看")
                .popover(isPresented: $versionsOpen, arrowEdge: .top) {
                    StreamVersionsPopover(stream: stream) { version in
                        versionsOpen = false
                        Task { await stream.openVersion(version, entry: entry) }
                    }
                }
            Button {
                Task {
                    if await stream.activate(entry, mount: false) { materialsOpen.toggle() }
                }
            } label: { Label("资料", systemImage: "paperclip") }.controlSize(.small)
                .help("当前需求所有版本共享的资料")
                .popover(isPresented: $materialsOpen, arrowEdge: .top) {
                    StreamMaterialsPopover(stream: stream, entry: entry, selection: model.selectionID)
                }
            Menu {
                Button("重命名需求…") { rename() }
                Button("编辑需求正文") { Task { await stream.activate(entry, part: .requirement) } }
                Button("复制 Prompt 工作稿") {
                    Task { await stream.copyWorkingPrompt(entry, to: .general) }
                }
                Button("在 Finder 显示需求") {
                    model.perform {
                        model.reveal(try model.store?.demandURL(entry.demand, file: .requirement).deletingLastPathComponent())
                    }
                }
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().controlSize(.small)
            .help("需求操作").accessibilityLabel("需求操作")
        }
    }

    private var activeControls: some View {
        HStack(spacing: StudioMetrics.tight) {
            if let preview {
                Label("Prompt V\(preview.version.number) · 只读", systemImage: "lock").font(.callout.weight(.medium))
                Spacer(minLength: 2)
                IconButton("复制版本原文", "doc.on.doc") { model.copySource(preview.text.value, to: .general) }
                Menu {
                    Button("与当前工作稿比较") { Task { await stream.compare(preview) } }
                    ForEach(stream.history.filter { $0 != preview.version }) { version in
                        Button("与 Prompt V\(version.number) 比较") { Task { await stream.compare(preview, against: version) } }
                    }
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help("比较 Prompt 版本").accessibilityLabel("比较 Prompt 版本")
                Button("从此版继续") { restoring = preview }.controlSize(.small)
                IconButton("回到 Prompt 工作稿", "arrow.uturn.backward") { Task { await stream.activate(entry) } }
            } else {
                Picker("编辑区域", selection: Binding(get: { stream.part }, set: { target in
                    Task { await stream.activate(entry, part: target) }
                })) {
                    Text("Prompt").tag(VaultDocument.prompt)
                    Text("需求正文").tag(VaultDocument.requirement)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Spacer(minLength: 3)
                EditorModeMenu(part: stream.part).environment(model)
                Button("保存 Prompt 版本", systemImage: "clock.badge.plus") { Task { await stream.saveVersion() } }
                    .controlSize(.small).keyboardShortcut("s", modifiers: [.command, .shift])
                    .disabled(model.buffer(.prompt).text.trimmed.isEmpty || model.progress != nil)
                IconButton("复制当前 Markdown 原文", "doc.on.doc") { model.copyBuffer(stream.part) }
            }
            IconButton("收起编辑器", "chevron.up") { Task { await stream.closeEditor() } }
        }
    }
}

private struct StreamMarkdownExcerpt: View {
    let source: String
    var body: some View {
        if source.trimmed.isEmpty {
            Text("点此编写 Prompt").font(.callout).foregroundStyle(StudioPalette.secondary)
        } else {
            Text(preview).font(.callout).foregroundStyle(StudioPalette.primary).lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    private var preview: AttributedString {
        let prefix = String(source.prefix(720))
        // Source links are not activated in a lightweight card. Only the
        // full native editor exposes explicitly invoked link actions.
        let safe = prefix.replacingOccurrences(of: #"!?\[([^\]\n]+)\]\([^\n)]{0,520}\)"#, with: "$1", options: .regularExpression)
        var result = (try? AttributedString(markdown: safe, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(safe)
        let links = result.runs.filter { $0.link != nil }.map(\.range)
        for range in links { result[range].link = nil }
        return result
    }
}

private struct StreamVersionsPopover: View {
    let stream: IntentStreamModel
    let onOpen: (PromptVersion) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: StudioMetrics.tight) {
            Heading(label: "Prompt 历史", count: stream.historyTotal)
            if stream.readingHistory, stream.history.isEmpty { ProgressView("读取版本目录…").controlSize(.small) }
            else if stream.history.isEmpty {
                Text("尚未显式保存版本。工作稿会自动保存，但不会自动生成历史。")
                    .font(.caption).foregroundStyle(StudioPalette.secondary)
            }
            ScrollView {
                LazyVStack(spacing: StudioMetrics.fine) {
                    ForEach(stream.history) { version in
                        Button {
                            onOpen(version)
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text("Prompt V\(version.number)").font(.callout.weight(.medium))
                                    Text(version.materials.map { "\($0.count) 项资料清单" } ?? "旧版未记录资料清单")
                                        .font(.caption).foregroundStyle(StudioPalette.secondary)
                                }
                                Spacer()
                                Text(version.created, format: .dateTime.month().day().hour().minute()).font(.caption.monospacedDigit())
                            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain).padding(StudioMetrics.fine)
                            .help(version.reason.isEmpty ? "打开这个不可改写的版本" : version.reason)
                    }
                }
            }.frame(maxHeight: 232)
            if stream.historyNext != nil {
                Button("查看更早的 5 个") { Task { await stream.loadHistory(more: true) } }
                    .controlSize(.small).disabled(stream.readingHistory)
            }
            if let selected = stream.documents.preview?.version, let list = selected.materials, !list.isEmpty {
                DisclosureGroup("V\(selected.number) 保存时的资料清单") {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(list, id: \.relativePath) { item in Text(item.filename).font(.caption).lineLimit(1).help(item.relativePath) }
                        }
                    }.frame(maxHeight: 110)
                }.font(.caption)
            }
        }.padding(StudioMetrics.regular).frame(width: 300)
            .task { await stream.loadHistory() }
    }
}

struct StreamDiffSheet: View {
    let comparison: StreamComparison
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: StudioMetrics.tight) {
            HStack {
                Label("Prompt V\(comparison.version.number) 与 " + (comparison.against.map { "V\($0.number)" } ?? "工作稿"), systemImage: "arrow.left.arrow.right").font(.headline)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if !comparison.diff.complete {
                Text("文档较长，仅显示双方开头，未计算全文差异。").font(.caption).foregroundStyle(StudioPalette.warning)
            }
            ScrollView([.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(comparison.diff.lines.indices, id: \.self) { index in
                        changeRow(comparison.diff.lines[index])
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.background(StudioPalette.canvas)
        }.padding(StudioMetrics.modal).frame(minWidth: 535, minHeight: 350)
    }

    private func changeRow(_ line: (change: StreamDiff.Change, text: String)) -> some View {
        let symbol: String, label: String, color: Color
        switch line.change {
        case .original: symbol = " "; label = "未变"; color = StudioPalette.primary
        case .removed: symbol = "−"; label = "已删除"; color = StudioPalette.error
        case .added: symbol = "+"; label = "新增"; color = StudioPalette.success
        }
        return Text(symbol + " " + line.text).font(.system(.callout, design: .monospaced)).foregroundStyle(color)
            .textSelection(.enabled).accessibilityLabel(label + "：" + line.text)
    }
}
