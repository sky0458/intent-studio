import AppKit
import StudioCore
import SwiftUI

struct StreamTimelinePane: View {
    var pane: IntentStreamModel
    let workspace: StreamWorkspace
    let openMaterials: () -> Void
    @State private var searchOpen = false
    @State private var leftTarget = false
    @State private var rightTarget = false
    @State private var rename: StreamTitleEdit?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            feed
        }
        .background(StudioPalette.window)
        .overlay(alignment: .leading) { dropEdge(after: false) }
        .overlay(alignment: .trailing) { dropEdge(after: true) }
        .accessibilityIdentifier("intent-stream-pane-" + (pane.project ?? "all"))
        .task(id: pane.query) { await pane.search() }
        .onChange(of: workspace.searchSerial) { _, _ in if workspace.activePane == pane.id { searchOpen = true } }
    }

    private var header: some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                Button { workspace.focus(pane) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: pane.project == nil ? "square.stack.3d.up" : "folder")
                        Text(pane.project ?? "全部项目").lineLimit(1)
                    }.font(.callout.weight(.semibold)).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .foregroundStyle(workspace.activePane == pane.id ? StudioPalette.accent : StudioPalette.primary)
                    .onDrag { StreamLaneDrag.provider(.pane(pane.id)) }
                    .help("拖动分屏标题可以排序")
                Spacer(minLength: 2)
                if pane.searching { ProgressView().controlSize(.mini).accessibilityLabel("正在查找需求") }
                IconButton(searchOpen ? "关闭搜索" : "搜索项目时间轴", "magnifyingglass") {
                    workspace.focus(pane); searchOpen.toggle()
                    if !searchOpen { pane.query = "" }
                }
                if workspace.panes.count > 1 {
                    IconButton("关闭分屏（不删除项目）", "xmark") { Task { await workspace.close(pane) } }
                }
            }.padding(.horizontal, 18).frame(height: 35)
            if searchOpen {
                StudioSearchField(prompt: "搜正文、Prompt、历史或资料", text: .init(get: { pane.query }, set: { pane.query = $0; workspace.changed() }),
                                  focusSerial: workspace.searchSerial)
                    .padding(.horizontal, 15).padding(.bottom, 5)
                if pane.searchLimited && !pane.searching {
                    Button("读取该范围的完整正文与历史") { Task { await pane.search(full: true) } }
                        .buttonStyle(.borderless).font(.caption).padding(.bottom, 4)
                }
            }
        }.background(StudioPalette.rail)
    }

    private var feed: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // The metadata window is capped. Lay out its inexpensive
                // rows once so a LazyVStack estimate cannot move the real
                // native anchor; read excerpt bytes only for visible rows.
                VStack(alignment: .leading, spacing: StudioMetrics.tight) {
                    if pane.next != nil {
                        Button("载入更早的 5 条", systemImage: "arrow.up") { page(.older, proxy: proxy) }
                            .buttonStyle(.plain).font(.caption).frame(maxWidth: .infinity)
                    }
                    if pane.entries.isEmpty {
                        if workspace.loading || pane.searching {
                            ProgressView("读取需求…").controlSize(.small).frame(maxWidth: .infinity).padding(.top, 28)
                        } else {
                            StudioEmptyNotice(title: pane.query.trimmed.isEmpty ? "写下第一条需求" : "没有匹配的需求",
                                              symbol: pane.query.trimmed.isEmpty ? "square.and.pencil" : "magnifyingglass")
                                .frame(maxWidth: .infinity).padding(.top, 24)
                        }
                    }
                    ForEach(pane.rows) { row in
                        switch row {
                        case .day(let date):
                            HStack(spacing: StudioMetrics.fine) {
                                Text(date, format: .dateTime.year().month().day().weekday()).font(.caption.weight(.semibold))
                                    .foregroundStyle(StudioPalette.secondary).accessibilityAddTraits(.isHeader)
                                Rectangle().frame(height: 1).foregroundStyle(StudioPalette.edge).accessibilityHidden(true)
                            }.padding(.vertical, 2)
                                .id(row.id)
                        case .demand(let entry):
                            VStack(spacing: 2) {
                                StreamDemandCard(entry: entry, stream: pane, rename: { rename = .init(entry: entry, title: entry.title ?? "") },
                                                 openMaterials: openMaterials)
                                if rename?.entry.id == entry.id { editTitle }
                            }.id(row.id)
                                .background(StreamViewportMarker(viewport: pane.viewport, id: row.id))
                        }
                    }
                    if pane.hasNewer {
                        Button("载入较新的 5 条", systemImage: "arrow.down") { page(.newer, proxy: proxy) }
                            .buttonStyle(.plain).font(.caption).frame(maxWidth: .infinity)
                    }
                    if pane.quick != nil { quick }
                    Color.clear.frame(height: 1).id(StreamBookmark.end).accessibilityHidden(true)
                }.padding(.horizontal, 14).padding(.vertical, StudioMetrics.tight)
                    .frame(maxWidth: pane.editorLayout == .columns ? 1200 : 970)
                    .background(StreamViewportProbe(viewport: pane.viewport))
                    .frame(maxWidth: .infinity)
            }.workspaceScrollEdge()
                .accessibilityIdentifier("intent-stream-timeline-" + (pane.project ?? "all"))
                .task {
                    pane.viewport.paging = { page($0, proxy: proxy) }
                    pane.viewport.visible = { pane.readVisibleExcerpts($0) }
                    pane.viewport.sampled = { mark, bottom in
                        // Reaching the bottom of an older 45-row window is
                        // not the same as reaching the current timeline end.
                        let newest = bottom && !pane.hasNewer
                        if newest != pane.isAtNewest || mark?.id != pane.viewportBookmark?.id ||
                            abs((mark?.inset ?? 0) - (pane.viewportBookmark?.inset ?? 0)) > 2 {
                            pane.isAtNewest = newest
                            pane.viewportBookmark = newest ? nil : mark
                            workspace.changed()
                        }
                    }
                    target(pane.viewportBookmark.map(StreamViewport.Target.bookmark) ?? .latest, proxy: proxy)
                }
                .onChange(of: pane.anchorSerial) { _, _ in
                    guard let anchor = pane.anchor else { return }
                    if anchor == StreamBookmark.end { target(.latest, proxy: proxy) }
                    else if let bookmark = pane.viewportBookmark, anchor == "demand:" + bookmark.id {
                        target(.bookmark(bookmark), proxy: proxy)
                    } else { target(.row(anchor), proxy: proxy) }
                }
                .onDisappear {
                    pane.viewport.paging = nil; pane.viewport.sampled = nil; pane.viewport.visible = nil
                    pane.stopVisibleExcerpts()
                }
                .onChange(of: pane.quickFocus) { _, _ in target(.latest, proxy: proxy) }
                .onChange(of: pane.mountedID) { previous, current in
                    if let current, current != previous, pane.viewport.bookmark?.id == nil {
                        target(.row("demand:" + current), proxy: proxy)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if !pane.isAtNewest && pane.quick == nil {
                        Button("返回最新", systemImage: "arrow.down.to.line") { pane.showLatest() }
                            .buttonStyle(.borderedProminent).controlSize(.small).padding(10)
                    }
                }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if pane.quick == nil && !workspace.index.projects.isEmpty {
                Button {
                    workspace.beginQuick(pane)
                } label: {
                    HStack {
                        Image(systemName: "square.and.pencil")
                        Text(pane.project == nil ? "在项目中快速记录…" : "写正文、Prompt，或粘贴资料…").lineLimit(1)
                        Spacer(minLength: 0)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).controlSize(.small).foregroundStyle(StudioPalette.secondary)
                    .padding(.horizontal, 16).frame(height: 35).background(StudioPalette.rail)
                    .accessibilityIdentifier("intent-quick-draft")
            }
        }
    }

    private func target(_ target: StreamViewport.Target, proxy: ScrollViewProxy) {
        pane.viewport.request(target) {
            switch target {
            case .latest: proxy.scrollTo(StreamBookmark.end, anchor: .bottom)
            case .row(let id): proxy.scrollTo(id, anchor: .top)
            case .bookmark(let mark): proxy.scrollTo("demand:" + mark.id, anchor: .top)
            }
        }
    }

    private func page(_ edge: StreamViewport.Edge, proxy: ScrollViewProxy) {
        let before = pane.viewport.bookmark ?? pane.viewportBookmark
        let old = pane.entries.first?.id
        let tail = pane.entries.last?.id
        switch edge {
        case .older: pane.loadMore(maintaining: nil)
        case .newer: pane.loadNewer(maintaining: nil)
        }
        if (old != pane.entries.first?.id || tail != pane.entries.last?.id), let before,
           pane.entries.contains(where: { $0.id == before.id }) {
            target(.bookmark(before), proxy: proxy)
        }
    }

    private var editTitle: some View {
        HStack {
            TextField("可选标题", text: Binding(get: { rename?.title ?? "" }, set: { rename?.title = $0 }))
                .textFieldStyle(.roundedBorder).onSubmit(commitEdit).modifier(StreamInitialFocus())
            IconButton("保存标题", "checkmark", action: commitEdit)
            IconButton("取消标题编辑", "xmark") { rename = nil }
        }
    }

    private func commitEdit() {
        guard let edit = rename else { return }
        Task { if await workspace.setTitle(edit.title, for: edit.entry) { rename = nil } }
    }

    private var quick: some View {
        VStack(alignment: .leading, spacing: StudioMetrics.fine) {
            HStack {
                Text("快速记录" + (pane.project == nil ? " · " + (workspace.orderedProjects.first(where: { !workspace.archived.contains($0.name) })?.name ?? "") : ""))
                    .font(.caption.weight(.medium)).lineLimit(1)
                Spacer()
                if pane.quick?.busy == true { ProgressView().controlSize(.mini) }
                else { Text("有内容才自动保存").font(.caption2).foregroundStyle(StudioPalette.secondary) }
                IconButton("关闭快速记录", "xmark") {
                    if pane.quick?.effective == true { _ = workspace.saveQuick(pane, activate: false) }
                    else { pane.quick = nil }
                }.disabled(pane.quick?.busy == true)
            }
            ForEach(VaultDocument.allCases) { part in
                StreamQuickEditor(
                    title: part == .requirement ? "需求正文" : "Prompt",
                    text: pane.quick?.text[part] ?? "", enablesInput: pane.quick?.busy != true,
                    focus: part == .requirement ? pane.quickFocus : 0,
                    edit: { value, composing, caret in
                        guard pane.quick?.busy != true else { return }
                        if composing { pane.quick?.composing = true; return }
                        let changed = pane.quick?.text[part] != value
                        pane.quick?.composing = false
                        guard changed else { return }
                        if part == .requirement { pane.quick?.text.requirement = value } else { pane.quick?.text.prompt = value }
                        pane.quick?.editing = part
                        pane.quick?.caret[part] = caret
                        pane.quick?.revision &+= 1
                    },
                    imports: { items in workspace.quickImport(items, part: part, into: pane) },
                    loseFocus: {
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(120))
                            // Leave focus moves between both quick fields alone.
                            // A completely untouched draft need not outlive the lane.
                            if workspace.activePane != pane.id, pane.quick?.effective == false { pane.quick = nil }
                        }
                    }).frame(height: 66)
                    .background(StudioPalette.canvas, in: RoundedRectangle(cornerRadius: 5))
                    .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(StudioPalette.edge).allowsHitTesting(false) }
            }
        }.padding(StudioMetrics.tight)
            .background(StudioPalette.canvas, in: RoundedRectangle(cornerRadius: StudioMetrics.smallRadius))
            .overlay { RoundedRectangle(cornerRadius: StudioMetrics.smallRadius).strokeBorder(StudioPalette.accent.opacity(0.6)).allowsHitTesting(false) }
            .task(id: pane.quick?.revision) {
                guard pane.quick?.effective == true else { return }
                do { try await Task.sleep(for: .milliseconds(440)) } catch { return }
                if pane.quick?.composing != true, pane.quick?.busy != true { _ = workspace.saveQuick(pane) }
            }
    }

    private func dropEdge(after: Bool) -> some View {
        let targeted = after ? $rightTarget : $leftTarget
        return Rectangle().fill(targeted.wrappedValue ? StudioPalette.accent.opacity(0.34) : Color.clear)
            .frame(width: 15).contentShape(Rectangle())
            .onDrop(of: [StreamLaneDrag.type], isTargeted: targeted) { items in
                StreamLaneDrag.resolve(items) { payload in
                    switch payload {
                    case .project(let project): _ = workspace.split(project: project, beside: pane.id, after: after)
                    case .pane(let from): workspace.move(from, beside: pane.id, after: after)
                    }
                }
            }.accessibilityHidden(true)
    }
}

private struct StreamTitleEdit {
    let entry: VaultStreamEntry
    var title: String
}

private struct StreamQuickEditor: NSViewRepresentable {
    let title: String
    let text: String
    let enablesInput: Bool
    let focus: Int
    let edit: (String, Bool, NSRange) -> Void
    let imports: ([VaultImport]) -> Void
    let loseFocus: () -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let clip = NSScrollView()
        clip.drawsBackground = false
        clip.borderType = .noBorder
        clip.hasVerticalScroller = true
        let field = Text()
        field.drawsBackground = false
        field.isRichText = false
        field.isAutomaticQuoteSubstitutionEnabled = false
        field.isAutomaticDashSubstitutionEnabled = false
        field.isAutomaticTextReplacementEnabled = false
        field.allowsUndo = true
        field.font = .systemFont(ofSize: 13)
        field.textContainerInset = NSSize(width: 7, height: 6)
        field.autoresizingMask = [.width]
        field.isHorizontallyResizable = false
        field.isVerticallyResizable = true
        field.textContainer?.widthTracksTextView = true
        field.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        field.registerForDraggedTypes([.fileURL, .png, .tiff])
        clip.documentView = field
        return clip
    }

    func updateNSView(_ view: NSScrollView, context: Context) {
        guard let field = view.documentView as? Text else { return }
        field.change = edit; field.imports = imports; field.loseFocus = loseFocus
        field.placeholder = title
        field.setAccessibilityLabel(title + "快速记录")
        if !field.hasMarkedText(), text != field.string { field.string = text }
        field.isEditable = enablesInput
        if focus > 0, focus != field.focusSerial {
            field.focusSerial = focus
            DispatchQueue.main.async { [weak field] in if let field { field.window?.makeFirstResponder(field) } }
        }
        field.needsDisplay = true
    }

    @MainActor final class Text: NSTextView {
        var placeholder = ""
        var focusSerial = 0
        var change: ((String, Bool, NSRange) -> Void)?
        var imports: (([VaultImport]) -> Void)?
        var loseFocus: (() -> Void)?
        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            if string.isEmpty {
                (placeholder as NSString).draw(at: .init(x: 12, y: 6),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.placeholderTextColor])
            }
        }
        override func didChangeText() { super.didChangeText(); change?(string, hasMarkedText(), selectedRange()); needsDisplay = true }
        override func unmarkText() { super.unmarkText(); change?(string, hasMarkedText(), selectedRange()) }
        override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
            super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
            change?(self.string, hasMarkedText(), self.selectedRange())
        }
        override func resignFirstResponder() -> Bool {
            let accepted = super.resignFirstResponder()
            if accepted { loseFocus?() }
            return accepted
        }
        override func paste(_ sender: Any?) {
            guard isEditable else { return }
            if NSPasteboard.general.availableType(from: [AttachmentClipboard.materialDragType, AttachmentClipboard.materialCopyType,
                                                           AttachmentClipboard.privateType]) != nil {
                if let text = NSPasteboard.general.string(forType: .string) { insertText(text, replacementRange: selectedRange()) }
                return
            }
            if let items = VaultPasteboard.attachments(from: .general) { imports?(items) }
            else { super.pasteAsPlainText(sender) }
        }
        override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
            if isEditable,
               sender.draggingPasteboard.availableType(from: [AttachmentClipboard.materialDragType, AttachmentClipboard.privateType,
                                                               AttachmentClipboard.materialCopyType]) == nil,
               sender.draggingPasteboard.availableType(from: [.fileURL, .png, .tiff]) != nil { return .copy }
            return []
        }
        override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
            guard draggingEntered(sender) == .copy, let items = VaultPasteboard.attachments(from: sender.draggingPasteboard) else { return false }
            imports?(items)
            return true
        }
    }
}
