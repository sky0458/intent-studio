import AppKit
import StudioCore
import SwiftUI

struct StreamDemandCard: View {
    let entry: VaultStreamEntry
    let stream: IntentStreamModel
    let rename: () -> Void
    let openMaterials: () -> Void
    @Environment(VaultSession.self) private var model
    @State private var hover = false
    @State private var versionsOpen = false
    @State private var restoring: PromptReading?
    @State private var dividerStart: Double?

    private var editing: Bool { stream.isEditing && stream.mountedID == entry.id }
    private var draft: Bool { stream.quick?.entry.id == entry.id }
    private var preview: PromptReading? { editing ? model.preview : nil }
    private var current: Bool { stream.activeID == entry.id }
    private var controlsVisible: Bool { hover || editing || versionsOpen }
    private var isolated: VaultDocument? { stream.solo ?? (stream.editorLayout == .tabs ? stream.part : nil) }

    var body: some View {
        VStack(alignment: .leading, spacing: StudioMetrics.fine) {
            header
            editorFields
        }.padding(8)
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
        HStack(spacing: 5) {
            Text(entry.modified, format: .dateTime.hour().minute())
                .font(.caption.monospacedDigit()).foregroundStyle(StudioPalette.secondary).accessibilityLabel("最后修改时间")
            if stream.project == nil { Chip(entry.demand.project) }
            if let title = entry.title, !title.trimmed.isEmpty {
                Text(title).font(.callout.weight(.semibold)).lineLimit(1).accessibilityAddTraits(.isHeader)
            }
            if draft {
                if model.progress != nil { ProgressView().controlSize(.mini) }
                else { Text(stream.displayMode == .reading ? "只读 · 可切换展示" : "有内容才保存").font(.caption2).foregroundStyle(StudioPalette.secondary).lineLimit(1) }
            }
            Spacer(minLength: 0)
            if controlsVisible {
                display
                Menu { options } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().controlSize(.mini)
                    .accessibilityLabel("更多需求操作").help("更多需求操作")
                    .accessibilityIdentifier("intent-record-more")
                    .popover(isPresented: $versionsOpen, arrowEdge: .top) {
                        StreamVersionsPopover(stream: stream) { version in
                            versionsOpen = false
                            Task { await stream.openVersion(version, entry: entry) }
                        }
                    }
            }
        }.frame(height: 23)
    }

    /// One small control owns layout and the shared representation state;
    /// neither legend needs its own title bar or mode switch.
    private var display: some View {
        Menu {
            Section("布局") {
                ForEach(StreamEditorLayout.allCases) { layout in
                    Button { stream.chooseEditorLayout(layout) } label: {
                        Label(layout.title, systemImage: stream.editorLayout == layout ? "checkmark" : layout.icon)
                    }
                }
            }
            Section("展示模式") {
                ForEach(VaultEditorMode.allCases) { mode in
                    Button { stream.chooseDisplayMode(mode) } label: {
                        Label(mode.title, systemImage: stream.displayMode == mode ? "checkmark" : mode.icon)
                    }
                }
            }
            if editing && stream.editorLayout != .tabs {
                Divider()
                Button(stream.solo == nil ? "最大化当前编辑区" : "恢复双区") {
                    guard !model.hasStreamComposition else { return }
                    stream.solo = stream.solo == nil ? stream.part : nil
                }
            }
        } label: { Image(systemName: stream.displayMode.icon) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).controlSize(.mini).fixedSize()
            .disabled(editing && model.progress != nil)
            .help("展示：\(stream.editorLayout.title) · \(stream.displayMode.title)")
            .accessibilityLabel("展示").accessibilityValue(stream.editorLayout.title + "，" + stream.displayMode.title)
            .accessibilityIdentifier("intent-shared-display")
    }

    @ViewBuilder private var options: some View {
        if !draft {
            Button(entry.title == nil ? "补充标题…" : "编辑标题…", systemImage: "textformat", action: rename)
            Button("打开需求正文") { open(.requirement) }
            Button("打开 Prompt 工作稿") { open(.prompt) }
            Button("Prompt 历史…", systemImage: "clock.arrow.circlepath") {
                if editing { versionsOpen = true }
                else { Task { if await stream.activate(entry, part: stream.part, mount: false) { versionsOpen = true } } }
            }.disabled(model.progress != nil)
            Button("这个需求的共享资料…", systemImage: "paperclip") {
                Task { if await stream.activate(entry, part: stream.part, mount: false) { openMaterials() } }
            }.disabled(model.progress != nil)
        } else {
            Button("当前项目的共享资料…", systemImage: "paperclip", action: openMaterials)
        }
        if editing {
            if let preview {
                Menu("比较 Prompt 版本", systemImage: "arrow.left.arrow.right") {
                    Button("与当前工作稿比较") { Task { await stream.compare(preview) } }
                    ForEach(stream.history.filter { $0 != preview.version }) { version in
                        Button("与 V\(version.number) 比较") { Task { await stream.compare(preview, against: version) } }
                    }
                }
                if let items = preview.version.materials {
                    Menu("保存时的资料清单（\(items.count)）") {
                        ForEach(items.prefix(40), id: \.relativePath) { item in Text(item.filename) }
                        if items.count > 40 { Text("还有 \(items.count - 40) 份，完整清单保留在该版本。") }
                    }
                }
                Button("从此版继续…") { restoring = preview }
                Button("回到 Prompt 工作稿", systemImage: "arrow.uturn.backward") { open(.prompt) }
            } else {
                Button("保存 Prompt 新版本", systemImage: "clock.badge.plus") { Task { await stream.saveVersion() } }
                    .disabled(model.buffer(.prompt).text.trimmed.isEmpty || model.progress != nil)
            }
            Button("复制当前 Markdown 原文", systemImage: "doc.on.doc") {
                if model.focused == .prompt, let preview { _ = model.copySource(preview.text.value, to: .general) }
                else { model.copyBuffer(model.focused) }
            }
            Button(draft && !model.draftHasContent ? "放弃空白记录" : "收起编辑器", systemImage: "chevron.up") {
                Task { await stream.closeEditor() }
            }.disabled(model.progress != nil)
        }
        if !draft {
            Button("复制 Prompt 工作稿", systemImage: "doc.on.doc") { Task { await stream.copyWorkingPrompt(entry, to: .general) } }
            Button("在 Finder 显示需求", systemImage: "arrow.up.right.square") {
                model.perform { model.reveal(try model.store?.demandURL(entry.demand, file: .requirement).deletingLastPathComponent()) }
            }
        }
    }

    private func open(_ part: VaultDocument) {
        guard !draft else { stream.showPart(part); return }
        Task { await stream.activate(entry, part: part) }
    }

    private var editorFields: some View {
        let layout = stream.editorLayout
        let showing = isolated
        let stacked = layout == .stacked && showing == nil
        // Quick capture is the same editing state and row ID before and
        // after commit. Browse shrinks the same pair to bounded excerpts.
        let height: CGFloat = editing ? (stacked ? 384 : 290) : (stacked ? 108 : 58)
        return GeometryReader { proxy in
            StreamEditorPair(layout: layout, fraction: stream.editorFraction, isolated: showing) {
                field(.requirement, hidden: showing == .prompt)
                if editing && showing == nil {
                    StreamResizeHandle(vertical: layout == .columns, changed: { delta in
                        if dividerStart == nil { dividerStart = stream.editorFraction }
                        let length = layout == .columns ? proxy.size.width : proxy.size.height
                        stream.editorFraction = min(0.8, max(0.2, (dividerStart ?? 0.54) + delta / max(length - DualEditorLayout.divider, 1)))
                    }, completed: { dividerStart = nil; stream.workspace?.changed() }, reset: {
                        stream.editorFraction = 0.5; stream.workspace?.changed()
                    }).accessibilityLabel("调整正文和 Prompt 比例")
                } else { Color.clear.allowsHitTesting(false).accessibilityHidden(true) }
                field(.prompt, hidden: showing == .requirement)
            }
        }.frame(height: height)
    }

    private func field(_ part: VaultDocument, hidden: Bool) -> some View {
        StreamFieldFrame {
            if editing {
                LiveMarkdownEditor(part: part, history: part == .prompt ? preview : nil)
                    .environment(model)
            } else {
                excerpt(part)
            }
        } legend: {
            if stream.editorLayout == .tabs {
                HStack(spacing: 7) {
                    ForEach(VaultDocument.allCases) { item in
                        Button { stream.showPart(item) } label: { title(of: item, selected: stream.part == item) }
                            .buttonStyle(.plain).disabled(stream.part == item)
                    }
                }.fixedSize()
            } else { title(of: part, selected: editing && stream.part == part).allowsHitTesting(false) }
        }.opacity(hidden ? 0 : 1).allowsHitTesting(!hidden).accessibilityHidden(hidden)
    }

    private func title(of part: VaultDocument, selected: Bool) -> some View {
        HStack(spacing: 3) {
            Text(part.title)
            if part == .prompt, let preview {
                Image(systemName: "lock").accessibilityHidden(true)
                Text("V\(preview.version.number) · 只读")
            }
        }.font(.caption2.weight(.semibold)).lineLimit(1)
            .foregroundStyle(selected ? StudioPalette.accent : StudioPalette.secondary)
    }

    private func excerpt(_ part: VaultDocument) -> some View {
        Button { open(part) } label: {
            StreamMarkdownExcerpt(source: stream.previews[entry.id]?[part] ?? "", mode: stream.displayMode)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.horizontal, 8).padding(.vertical, 1).contentShape(Rectangle())
        }.buttonStyle(.plain)
            .help("打开\(part.title)。从资料小窗拖入这里会在最近的编辑位置插入；活跃编辑区支持精确落点。")
            .accessibilityIdentifier("intent-stream-edit-" + entry.id + "-" + part.rawValue)
            .onDrop(of: [WorkspaceMaterialDrag.type], isTargeted: nil) {
                WorkspaceMaterialDrag.receive($0) { payload in
                    guard await stream.activate(entry, part: part) else { return }
                    await payload.insert(into: model, part: part, preferCaret: true)
                }
            }
    }
}

/// The border starts halfway up the short label. Its backing masks the line,
/// leaving the native editor itself to occupy the whole field below it.
private struct StreamFieldFrame<Content: View, Legend: View>: View {
    @ViewBuilder let content: Content
    @ViewBuilder let legend: Legend

    var body: some View {
        content.frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: StudioMetrics.smallRadius))
            .padding(.top, 9)
            .background {
                RoundedRectangle(cornerRadius: StudioMetrics.smallRadius)
                    .strokeBorder(StudioPalette.edge, lineWidth: 0.75)
                    .padding(.top, 6)
            }
            .overlay(alignment: .topLeading) {
                legend.padding(.horizontal, 4).background(StudioPalette.canvas)
                    .padding(.leading, 9)
            }
    }
}

struct StreamEditorPair: Layout {
    let layout: StreamEditorLayout
    let fraction: Double
    let isolated: VaultDocument?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 550, height: 360))
    }

    func regions(in bounds: CGRect) -> [CGRect] {
        if let isolated {
            let sliver = CGRect(origin: bounds.origin, size: .zero)
            return isolated == .requirement ? [bounds, sliver, sliver] : [sliver, sliver, bounds]
        }
        let columns = layout == .columns
        let extent = max(0, columns ? bounds.width : bounds.height)
        let gap = min(extent, DualEditorLayout.divider)
        let available = extent - gap
        let requested = fraction.isFinite ? min(0.8, max(0.2, fraction)) : 0.54
        // The compact browse card and the expanded editor use the same
        // normalized fraction; reserve enough horizontal space for each label.
        let limit = columns ? min(available / 2, 80) : available * 0.2
        let first = min(available - limit, max(limit, available * requested)).rounded(.down)
        let rest = available - first
        if columns {
            return [.init(x: bounds.minX, y: bounds.minY, width: first, height: bounds.height),
                    .init(x: bounds.minX + first, y: bounds.minY, width: gap, height: bounds.height),
                    .init(x: bounds.minX + first + gap, y: bounds.minY, width: rest, height: bounds.height)]
        }
        return [.init(x: bounds.minX, y: bounds.minY, width: bounds.width, height: first),
                .init(x: bounds.minX, y: bounds.minY + first, width: bounds.width, height: gap),
                .init(x: bounds.minX, y: bounds.minY + first + gap, width: bounds.width, height: rest)]
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        // Moving/hiding changes geometry only. The native pair keeps its
        // source, first responder, undo and attached media providers.
        for (view, rect) in zip(subviews, regions(in: bounds)) {
            view.place(at: rect.origin, anchor: .topLeading, proposal: .init(rect.size))
        }
    }
}

private struct StreamMarkdownExcerpt: View {
    let source: String
    let mode: VaultEditorMode
    var body: some View {
        if source.trimmed.isEmpty {
            Text("点此打开").font(.caption).foregroundStyle(StudioPalette.secondary)
        } else if mode == .source {
            Text(String(source.prefix(720))).font(.system(.caption, design: .monospaced))
                .foregroundStyle(StudioPalette.primary).lineLimit(2)
        } else {
            Text(preview).font(.callout).foregroundStyle(StudioPalette.primary).lineLimit(2)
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
