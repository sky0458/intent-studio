import AppKit
import StudioCore
import SwiftUI

struct StreamDemandCard: View {
    let entry: VaultStreamEntry
    let stream: IntentStreamModel
    let rename: () -> Void
    let openMaterials: () -> Void
    @State private var versionsOpen = false
    @State private var hover = false
    @State private var restoring: PromptReading?
    @State private var dividerStart: Double?
    private var current: Bool { stream.isEditing && stream.activeID == entry.id }
    private var editing: Bool { current && stream.mountedID == entry.id }
    private var model: VaultSession { stream.documents }
    private var preview: PromptReading? { editing ? model.preview : nil }
    private var controlsVisible: Bool { hover || editing || versionsOpen }

    var body: some View {
        VStack(alignment: .leading, spacing: StudioMetrics.fine) {
            header
            if editing {
                activeControls
                nativeEditors
            } else {
                collapsed
            }
        }.padding(10)
            .background(StudioPalette.canvas, in: RoundedRectangle(cornerRadius: StudioMetrics.cardRadius))
            .overlay { RoundedRectangle(cornerRadius: StudioMetrics.cardRadius)
                .strokeBorder(editing ? StudioPalette.accent.opacity(0.54) : StudioPalette.edge, lineWidth: editing ? 1 : 0.7)
                .allowsHitTesting(false) }
            .onHover { hover = $0 }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("intent-stream-card-" + entry.id)
            .onChange(of: current) { _, current in if !current { versionsOpen = false } }
            .contextMenu { options }
            .confirmationDialog("用这个版本继续编辑？",
                                isPresented: Binding(get: { restoring != nil }, set: { if !$0 { restoring = nil } }),
                                titleVisibility: .visible, presenting: restoring) { item in
                Button("替换当前工作稿") { Task { await stream.restore(item, entry: entry) } }
                Button("取消", role: .cancel) {}
            } message: { item in Text("以 V\(item.version.number) 的原文替换工作稿，不改动任何已保存版本。") }
    }

    private var header: some View {
        HStack(spacing: 2) {
            Text(entry.modified, format: .dateTime.hour().minute())
                .font(.caption.monospacedDigit()).foregroundStyle(StudioPalette.secondary).accessibilityLabel("最后修改时间")
            if stream.project == nil { Chip(entry.demand.project) }
            if let title = entry.title, !title.trimmed.isEmpty {
                Text(title).font(.callout.weight(.semibold)).lineLimit(1).accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 2)
            HStack(spacing: 0) {
                IconButton("最近五个 Prompt 版本", "clock.arrow.circlepath") {
                    Task { if await stream.activate(entry, part: stream.part, mount: false) { versionsOpen.toggle() } }
                }.popover(isPresented: $versionsOpen, arrowEdge: .top) {
                    StreamVersionsPopover(stream: stream) { version in
                        versionsOpen = false
                        Task { await stream.openVersion(version, entry: entry) }
                    }
                }
                IconButton("这个需求的共享资料", "paperclip") {
                    Task {
                        if await stream.activate(entry, part: stream.part, mount: false) { openMaterials() }
                    }
                }
                Menu { options } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().controlSize(.small)
                    .help("需求操作").accessibilityLabel("需求操作")
            }.opacity(controlsVisible ? 1 : 0)
                .allowsHitTesting(controlsVisible).accessibilityHidden(!controlsVisible)
        }.frame(height: 28)
    }

    @ViewBuilder private var options: some View {
        Button(entry.title == nil ? "补充标题…" : "编辑标题…", systemImage: "textformat", action: rename)
        Button("编辑需求正文") { open(.requirement) }
        Button("编辑 Prompt") { open(.prompt) }
        Button("复制 Prompt 工作稿", systemImage: "doc.on.doc") { Task { await stream.copyWorkingPrompt(entry, to: .general) } }
        Button("在 Finder 显示需求", systemImage: "arrow.up.right.square") {
            model.perform { model.reveal(try model.store?.demandURL(entry.demand, file: .requirement).deletingLastPathComponent()) }
        }
    }

    private func open(_ part: VaultDocument) {
        Task { await stream.activate(entry, part: part) }
    }

    @ViewBuilder private var collapsed: some View {
        switch stream.editorLayout {
        case .stacked:
            VStack(alignment: .leading, spacing: 4) {
                snippet(.requirement)
                Divider()
                snippet(.prompt)
            }
        case .columns:
            HStack(alignment: .top, spacing: 6) {
                snippet(.requirement)
                Divider()
                snippet(.prompt)
            }.fixedSize(horizontal: false, vertical: true)
        case .tabs:
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Label(stream.part.title, systemImage: "text.document").font(.caption2).foregroundStyle(StudioPalette.secondary)
                    Spacer()
                    if hover { Button(stream.part == .prompt ? "改写正文" : "改写 Prompt") { open(stream.part == .prompt ? .requirement : .prompt) }.font(.caption2).buttonStyle(.borderless) }
                }.frame(height: 20)
                snippet(stream.part, label: false)
            }
        }
    }

    private func snippet(_ part: VaultDocument, label: Bool = true) -> some View {
        Button {
            open(part)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                if label { Text(part.title).font(.caption2.weight(.medium)).foregroundStyle(StudioPalette.secondary) }
                StreamMarkdownExcerpt(source: stream.previews[entry.id]?[part] ?? "")
            }.frame(maxWidth: .infinity, minHeight: label ? 54 : 38, maxHeight: label ? 54 : 38, alignment: .topLeading)
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .help("编辑\(part.title)。从资料小窗拖入这里会在最近的编辑位置插入；活跃编辑区支持精确落点。")
            .accessibilityIdentifier("intent-stream-edit-" + entry.id + "-" + part.rawValue)
            .onDrop(of: [WorkspaceMaterialDrag.type], isTargeted: nil) {
                WorkspaceMaterialDrag.receive($0) { payload in
                    guard await stream.activate(entry, part: part) else { return }
                    await payload.insert(into: model, part: part, preferCaret: true)
                }
            }
    }

    private var activeControls: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 3) {
                Menu {
                    ForEach(StreamEditorLayout.allCases) { mode in
                        Button {
                            stream.editorLayout = mode; stream.solo = nil; stream.workspace?.changed()
                        } label: {
                            Label(mode.title, systemImage: stream.editorLayout == mode ? "checkmark" : mode.icon)
                        }
                    }
                    Divider()
                    Button(stream.solo != nil ? "恢复双区" : "最大化当前编辑区") {
                        stream.solo = stream.solo == nil ? model.focused : nil
                    }
                } label: {
                    Image(systemName: stream.editorLayout.icon)
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help("正文和 Prompt 的布局").accessibilityLabel("正文和 Prompt 的布局")
                if stream.editorLayout == .tabs && stream.solo == nil {
                    ForEach(VaultDocument.allCases) { part in
                        Button(part.title) {
                            if part == .prompt, preview != nil { stream.switchPartKeepingPreview(part) }
                            else { open(part) }
                        }.buttonStyle(.borderless).controlSize(.mini)
                            .foregroundStyle(stream.part == part ? StudioPalette.accent : StudioPalette.secondary)
                    }
                }
                Spacer(minLength: 2)
                if preview == nil {
                    IconButton("保存 Prompt 新版本（⌘⇧S）", "clock.badge.plus") { Task { await stream.saveVersion() } }
                        .keyboardShortcut("s", modifiers: [.command, .shift])
                        .disabled(model.buffer(.prompt).text.trimmed.isEmpty || model.progress != nil)
                }
                IconButton("复制当前 Markdown 原文", "doc.on.doc") {
                    if model.focused == .prompt, let preview { _ = model.copySource(preview.text.value, to: .general) }
                    else { model.copyBuffer(model.focused) }
                }
                IconButton("收起编辑器", "chevron.up") { Task { await stream.closeEditor() } }
            }
            if let preview {
                HStack(spacing: 3) {
                    Label("V\(preview.version.number) · 只读", systemImage: "lock").font(.caption.weight(.medium))
                    Spacer(minLength: 2)
                    Menu {
                        Button("与当前工作稿比较") { Task { await stream.compare(preview) } }
                        ForEach(stream.history.filter { $0 != preview.version }) { version in
                            Button("与 V\(version.number) 比较") { Task { await stream.compare(preview, against: version) } }
                        }
                        if let items = preview.version.materials {
                            Menu("保存时的资料清单（\(items.count)）") {
                                ForEach(items.prefix(40), id: \.relativePath) { item in Text(item.filename) }
                                if items.count > 40 { Text("还有 \(items.count - 40) 份，完整清单保留在该版本。") }
                            }
                        }
                    } label: { Image(systemName: "arrow.left.arrow.right") }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("比较 Prompt 版本")
                    Button("从此版继续") { restoring = preview }.controlSize(.small)
                    IconButton("回到 Prompt 工作稿", "arrow.uturn.backward") { open(.prompt) }
                }
            }
        }
    }

    private var nativeEditors: some View {
        let hidden = stream.solo ?? (stream.editorLayout == .tabs ? stream.part : nil)
        return GeometryReader { proxy in
            StreamEditorPair(layout: stream.editorLayout, fraction: stream.editorFraction, isolated: hidden) {
                surface(.requirement, hidden: hidden == .prompt)
                if hidden != nil { Color.clear.frame(width: 0, height: 0) }
                else {
                    StreamResizeHandle(vertical: stream.editorLayout == .columns, changed: { delta in
                        if dividerStart == nil { dividerStart = stream.editorFraction }
                        let length = stream.editorLayout == .columns ? proxy.size.width : proxy.size.height
                        stream.editorFraction = min(0.8, max(0.2, (dividerStart ?? 0.54) + delta / max(length, 1)))
                    }, completed: { dividerStart = nil; stream.workspace?.changed() }, reset: {
                        stream.editorFraction = 0.5; stream.workspace?.changed()
                    }).accessibilityLabel("调整正文和 Prompt 比例")
                }
                surface(.prompt, hidden: hidden == .requirement)
            }
        }.frame(height: stream.editorLayout == .stacked && hidden == nil ? 395 : 305)
    }

    private func surface(_ part: VaultDocument, hidden: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 3) {
                Button(part.title) { open(part) }.font(.caption.weight(.medium)).buttonStyle(.plain).lineLimit(1)
                Spacer(minLength: 0)
                if part == .requirement || preview == nil { EditorModeMenu(part: part).environment(model) }
            }.padding(.horizontal, 7).frame(height: 24).background(StudioPalette.rail)
            LiveMarkdownEditor(part: part, history: part == .prompt ? preview : nil)
                .environment(model)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .background(StudioPalette.canvas)
            .clipShape(RoundedRectangle(cornerRadius: StudioMetrics.smallRadius))
            .overlay { RoundedRectangle(cornerRadius: StudioMetrics.smallRadius).strokeBorder(StudioPalette.edge, lineWidth: 0.75).allowsHitTesting(false) }
            .opacity(hidden ? 0 : 1).allowsHitTesting(!hidden).accessibilityHidden(hidden)
    }
}

struct StreamEditorPair: Layout {
    let layout: StreamEditorLayout
    let fraction: Double
    let isolated: VaultDocument?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 550, height: 360))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let regions: [CGRect]
        if let isolated {
            // Moving or hiding a pane changes only geometry. Keep the same
            // native editors, their text, undo and attached media providers.
            let sliver = CGRect(origin: bounds.origin, size: .zero)
            regions = isolated == .requirement ? [bounds, sliver, sliver] : [sliver, sliver, bounds]
        } else {
            let direction: EditorDirection = layout == .columns ? .sideBySide : .stacked
            regions = DualEditorLayout(direction: direction, fraction: fraction).regions(in: bounds)
        }
        for (view, rect) in zip(subviews, regions) {
            view.place(at: rect.origin, anchor: .topLeading, proposal: .init(rect.size))
        }
    }
}

private struct StreamMarkdownExcerpt: View {
    let source: String
    var body: some View {
        if source.trimmed.isEmpty {
            Text("点此编辑").font(.caption).foregroundStyle(StudioPalette.secondary)
        } else {
            Text(preview).font(.callout).foregroundStyle(StudioPalette.primary).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    private var preview: AttributedString {
        let prefix = String(source.prefix(720))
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
