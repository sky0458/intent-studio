import AppKit
import StudioCore
import SwiftUI

struct VaultWorkArea: View {
    @Environment(VaultSession.self) private var model
    private let splitSpace = "intent-editor-split"

    var body: some View {
        VStack(spacing: 0) {
            if model.demand != nil {
                editors.id(model.selectionID)
            } else { welcome }
            Divider()
            status
        }
        .sheet(item: Binding(get: { model.materialReferenceSearch }, set: { model.materialReferenceSearch = $0 })) { query in
            MaterialReferencesSheet(search: query)
        }
        .sheet(item: Binding(get: { model.materialPreview }, set: { model.materialPreview = $0 })) { state in
            if let context = model.materialPreviewContext(state) {
                AttachmentPreview(request: state.request, context: context)
            }
        }
    }

    private var editors: some View {
        GeometryReader { bounds in
            let direction = model.layout.direction
            let geometry = DualEditorLayout(direction: direction, fraction: model.layout.fraction)
            geometry {
                RequirementPane()
                DividerHandle(direction: direction)
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(splitSpace))
                        .onChanged { change in resize(change.location, geometry: geometry, size: bounds.size, finished: false) }
                        .onEnded { change in resize(change.location, geometry: geometry, size: bounds.size, finished: true) })
                    .accessibilityAdjustableAction { change in
                        switch change {
                        case .increment: model.resize(model.layout.fraction + 0.05, finished: true)
                        case .decrement: model.resize(model.layout.fraction - 0.05, finished: true)
                        @unknown default: break
                        }
                    }
                PromptPane()
            }
            .coordinateSpace(name: splitSpace)
        }
    }

    private func resize(_ point: CGPoint, geometry: DualEditorLayout, size: CGSize, finished: Bool) {
        let offset = geometry.direction == .stacked ? point.y : point.x
        model.resize(geometry.fraction(at: offset, in: size), finished: finished)
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 13) {
            Image(systemName: "folder").font(.system(size: 35, weight: .light)).foregroundStyle(StudioPalette.accent)
            Text(model.project?.name ?? "把需求放进你的资源库").font(.system(size: 25, weight: .semibold))
            if let project = model.project {
                Text("从左侧展开项目并选择需求。在项目下新建时，输入名称，回车即可建档。")
                    .foregroundStyle(.secondary)
                HStack {
                    Button("新建需求") { model.beginCreation(in: project.id) }.buttonStyle(.borderedProminent)
                    Button("附件目录…") { model.attachmentSettings = true }
                }
            } else {
                Text("正文和 Prompt 同屏。项目、Markdown 和附件都是 Finder 可见的文件。")
                    .foregroundStyle(.secondary)
                if model.store == nil {
                    Button("选择资源库…") { model.chooseLibrary() }.buttonStyle(.borderedProminent)
                } else if model.tree.isEmpty {
                    Button("新建项目") { model.beginCreation(in: nil) }.buttonStyle(.borderedProminent)
                }
            }
        }.frame(maxWidth: 390, alignment: .leading)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var status: some View {
        HStack(spacing: 8) {
            Label("本地文件", systemImage: "internaldrive")
            if model.demand != nil {
                Divider().frame(height: 12)
                Label(model.dirty ? "尚未保存" : "已保存到磁盘",
                      systemImage: model.dirty ? "pencil" : "checkmark.circle")
                    .foregroundStyle(model.dirty ? StudioPalette.warning : StudioPalette.secondary)
                IconButton("在 Finder 显示当前文件", "arrow.up.right.square") {
                    if let demand = model.demand {
                        model.perform { model.reveal(try model.store?.demandURL(demand, file: model.focused)) }
                    }
                }.disabled(model.progress != nil)
            }
            Spacer()
            if let progress = model.progress {
                ProgressView().controlSize(.small)
                Text(progress + " · 另一编辑区仍可使用").lineLimit(1)
            } else {
                if model.notice.isEmpty {
                    Text("正文、Prompt 与原始材料均可粘贴").lineLimit(1)
                } else {
                    Label(model.notice, systemImage: "info.circle")
                        .foregroundStyle(StudioPalette.primary).lineLimit(1).help(model.notice)
                }
            }
        }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 13)
            .frame(height: 29).background(StudioPalette.rail)
    }
}

private struct DividerHandle: View {
    let direction: EditorDirection
    @State private var hover = false
    var body: some View {
        ZStack {
            Rectangle().fill(hover ? StudioPalette.selectionWash : StudioPalette.rail)
            Capsule().fill(hover ? StudioPalette.accent : StudioPalette.edge)
                .frame(width: direction == .stacked ? 31 : 3, height: direction == .stacked ? 3 : 31)
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .accessibilityLabel("调整正文与 Prompt 的分隔")
    }
}

private struct RequirementPane: View {
    @Environment(VaultSession.self) private var model
    @State private var compactMaterials = false

    var body: some View {
        GeometryReader { size in
            let dockFits = size.size.width >= 510 && size.size.height >= 204
            let selection = model.selectionID
            VStack(spacing: 0) {
                StudioPaneHeader(title: "需求正文", symbol: "doc.plaintext") {
                    Button {
                        toggleMaterials(dockFits: dockFits)
                    } label: {
                        Label("原始材料", systemImage: "paperclip").lineLimit(1)
                    }.controlSize(.small).help("拖动已选原件到正文或 Prompt；空格快速预览")
                        .popover(isPresented: $compactMaterials) {
                            materialTarget(selection: selection).frame(width: 285, height: 350)
                        }
                    EditorModeMenu(part: .requirement)
                    IconButton("导入文件到正文", "square.and.arrow.down") { model.chooseFiles() }
                        .keyboardShortcut("i").disabled(!model.mayInsertMaterials(into: .requirement, selection: selection))
                }
                Divider()
                HStack(spacing: 0) {
                    LiveMarkdownEditor(part: .requirement)
                    if dockFits && model.dockOpen {
                        Divider()
                        materialTarget(selection: selection).frame(width: 222)
                    }
                }
            }
            .onChange(of: model.materialToggleSerial) { _, _ in toggleMaterials(dockFits: dockFits) }
            .onChange(of: model.materialReveal) { _, reveal in
                if reveal != nil && !dockFits { compactMaterials = true }
            }
        }
    }

    private func toggleMaterials(dockFits: Bool) {
        if dockFits { model.dockOpen.toggle(); if model.dockOpen { model.loadAttachments() } }
        else { compactMaterials.toggle(); if compactMaterials { model.loadAttachments() } }
    }

    private func materialTarget(selection: UUID) -> some View {
        let acceptReference: (NSPasteboard) -> Bool = { board in
            model.pasteCopiedMaterials(board, at: model.attachmentInsertion(in: .requirement), into: .requirement,
                                       selection: selection, includeEditorCopies: true)
        }
        return MaterialPasteTarget(enabled: model.mayInsertMaterials(into: .requirement, selection: selection), accepted: {
            model.startMaterialPaste($0, selection: selection)
        }, acceptReference: acceptReference) {
            OriginalMaterialsBoard(paste: {
                let board = NSPasteboard.general
                if acceptReference(board) { return }
                if let data = VaultPasteboard.attachments(from: board) {
                    model.startMaterialPaste(data, selection: selection)
                } else {
                    model.error = "剪贴板没有可粘贴的图片或本地文件。普通文本请粘贴到编辑器。"
                }
            }).environment(model)
        }
    }
}

private struct OriginalMaterialsBoard: View {
    @Environment(VaultSession.self) private var model
    let paste: () -> Void

    var body: some View {
        let shownSelection = model.selectionID
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 3) {
                Heading(label: "原始材料", count: model.assets.count)
                Spacer(minLength: 1)
                IconButton("设置项目附件目录", "gearshape") { model.attachmentSettings = true }
                    .disabled(model.progress != nil)
            }
            StudioSearchField(prompt: "筛选材料", text: Binding(get: { model.materialSearch }, set: { model.filterMaterials($0) }))
            Picker("材料分类", selection: Binding(get: { model.selectedGroup }, set: { model.chooseGroup($0) })) {
                Text("全部").tag(Optional<VaultAttachmentGroup>.none)
                ForEach(VaultAttachmentGroup.allCases) { group in
                    let count = model.assets.count { $0.group == group }
                    if count > 0 { Text("\(group.label) \(count)").tag(Optional(group)) }
                }
            }.controlSize(.small)
            if let problem = model.materialProblem {
                StudioEmptyNotice(title: "无法读取原件", symbol: "exclamationmark.triangle", detail: problem, warning: true)
            } else if model.assets.isEmpty {
                StudioEmptyNotice(title: "还没有材料", symbol: "paperclip", detail: "粘贴或导入文件后，可直接在两栏引用。")
            } else if model.materialsInSelectedGroup.isEmpty {
                StudioEmptyNotice(title: "没有符合条件的材料", symbol: "magnifyingglass")
            }
            MaterialTable(files: model.materialsInSelectedGroup, sizes: model.materialSizes, selection: model.materialSelection,
                reveal: model.materialReveal, model: model)
                .frame(minHeight: 32, maxHeight: .infinity)

            let chosen = model.selectedMaterials
            if !chosen.isEmpty {
                HStack(spacing: 4) {
                    Text("已选 \(chosen.count) 项").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 1)
                    Menu("插入") {
                        ForEach(VaultDocument.allCases) { part in
                            Button("插入到\(part.materialTargetName)") {
                                _ = model.insertMaterials(chosen, into: part, selection: shownSelection)
                            }.disabled(!model.mayInsertMaterials(into: part, selection: shownSelection))
                        }
                    }
                    .fixedSize()
                    .controlSize(.small)
                    .disabled(chosen.count > MaterialLinkEdit.limit || VaultDocument.allCases.allSatisfy {
                        !model.mayInsertMaterials(into: $0, selection: model.selectionID)
                    })
                    .help("⌘↩ 插入到\(model.lastMaterialTarget.materialTargetName) · 空格预览")
                    .accessibilityHint("⌘回车插入到\(model.lastMaterialTarget.materialTargetName)")
                    if chosen.count == 1, let first = chosen.first {
                        IconButton("查看引用情况", "link") { model.inspectMaterialReferences(first) }
                    }
                }
            }
            Button(action: paste) {
                Label("粘贴图片／文件到正文", systemImage: "clipboard")
                    .lineLimit(1)
            }.controlSize(.small)
                .disabled(!model.mayInsertMaterials(into: .requirement, selection: model.selectionID))
                .help("可点击材料区后按 ⌘V；已入库的材料可直接拖到两栏")
        }.padding(9).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(StudioPalette.rail)
    }
}

private struct PromptPane: View {
    @Environment(VaultSession.self) private var model
    @State private var files: PickerTarget?
    @State private var versionsOpen = false

    var body: some View {
        VStack(spacing: 0) {
            StudioPaneHeader(title: "Prompt", symbol: "text.bubble") {
                ViewThatFits(in: .horizontal) {
                    Button { chooseLinks() } label: {
                        Label("插入附件链接", systemImage: "paperclip").fixedSize()
                    }.controlSize(.small)
                    IconButton("插入附件链接到 Prompt", "paperclip") { chooseLinks() }
                }.disabled(!model.mayInsertMaterials(into: .prompt, selection: model.selectionID))
                    .popover(item: $files) { target in
                        PromptAssetPicker(files: model.assets, failure: model.materialProblem) { asset in
                            _ = model.insertMaterials([asset], into: .prompt, selection: target.id)
                            files = nil
                        }
                    }
                EditorModeMenu(part: .prompt)
                IconButton("复制 Prompt 原文", "document.on.document") { model.copyBuffer(.prompt) }
                IconButton("Prompt 历史 \(model.versionRows.count)", "clock.arrow.circlepath") {
                    model.stopPreview()
                    versionsOpen.toggle()
                }.disabled(model.progress != nil)
                    .popover(isPresented: $versionsOpen) { PromptHistoryView() }
            }
            Divider()
            LiveMarkdownEditor(part: .prompt)
        }
        .onAppear { openRequestedHistory() }
        .onChange(of: model.editorRevealSerial) { _, _ in openRequestedHistory() }
    }

    private func openRequestedHistory() {
        if let requested = model.requestedHistoryVersion, model.preview?.version == requested {
            model.requestedHistoryVersion = nil
            versionsOpen = true
        }
    }

    private func chooseLinks() {
        guard model.mayInsertMaterials(into: .prompt, selection: model.selectionID) else { return }
        model.loadAttachments()
        files = PickerTarget(id: model.selectionID)
    }

    private struct PickerTarget: Identifiable { let id: UUID }
}

private struct PromptAssetPicker: View {
    let files: [VaultAttachment]
    let failure: String?
    let select: (VaultAttachment) -> Void
    @State private var filter = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("插入原件链接").font(.headline)
            Text("共享本项目的原件，不复制文件。").font(.caption).foregroundStyle(.secondary)
            if let failure {
                Text(failure).font(.callout).foregroundStyle(StudioPalette.error)
            } else if files.isEmpty {
                Text("请先在正文的「原始材料」导入附件。").font(.callout).foregroundStyle(.secondary)
            } else {
                TextField("搜索文件名", text: $filter).textFieldStyle(.roundedBorder)
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(files.filter { filter.trimmed.isEmpty || $0.filename.localizedStandardContains(filter.trimmed) }) { file in
                            Button { select(file) } label: {
                                Label(file.filename, systemImage: file.group == .images ? "photo" : "doc")
                                    .lineLimit(2).railItem(false)
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
        }.padding(13).frame(width: 270, height: 286, alignment: .topLeading)
    }
}

private struct PromptHistoryView: View {
    @Environment(VaultSession.self) private var model
    @State private var confirm = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Heading(label: "Prompt 历史", count: model.versionRows.count)
            if let previous = model.preview {
                HStack {
                    Chip("V\(previous.version.number) · 已保存 · 只读")
                    Spacer()
                    IconButton("较旧的版本", "chevron.left") { showNeighbor(from: previous.version, offset: 1) }
                        .disabled(neighbor(from: previous.version, offset: 1) == nil)
                    IconButton("较新的版本", "chevron.right") { showNeighbor(from: previous.version, offset: -1) }
                        .disabled(neighbor(from: previous.version, offset: -1) == nil)
                    Button("列表") { model.stopPreview() }
                }
                LiveMarkdownEditor(part: .prompt, history: previous)
                Button("复制历史 Markdown 原文") { model.copySource(previous.text.value, to: .general) }
                Button("用作 Prompt 工作稿…") { confirm = true }
                    .disabled(model.progress != nil)
            } else if model.versionRows.isEmpty {
                StudioEmptyNotice(title: "尚未保存版本", symbol: "clock", detail: "工具栏的「保存 Prompt 版本」只会保存当前 Prompt。")
            } else {
                Label("当前工作稿在编辑区", systemImage: "pencil")
                    .font(.caption).foregroundStyle(StudioPalette.secondary)
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(model.versionRows) { item in
                            Button {
                                model.perform { try model.showVersion(item) }
                            } label: {
                                Label("V\(item.number) · \(item.created.stamp)", systemImage: "clock")
                                    .railItem(false)
                            }.buttonStyle(.plain).disabled(model.progress != nil)
                        }
                    }
                }
            }
        }.padding(StudioMetrics.regular).frame(width: 390, height: 330, alignment: .topLeading)
            .confirmationDialog("替换当前 Prompt 工作稿？", isPresented: $confirm, titleVisibility: .visible) {
                Button("替换工作稿", role: .destructive) { model.perform { try model.usePreview() } }
            } message: {
                Text("当前工作稿未另存版本的内容将被替换。要保留这些修改，请先取消并保存版本。正文、原件和已有历史不会改变。")
            }
    }

    private func neighbor(from version: PromptVersion, offset: Int) -> PromptVersion? {
        guard let index = model.versionRows.firstIndex(of: version), model.versionRows.indices.contains(index + offset) else { return nil }
        return model.versionRows[index + offset]
    }

    private func showNeighbor(from version: PromptVersion, offset: Int) {
        if let entry = neighbor(from: version, offset: offset) { model.perform { try model.showVersion(entry) } }
    }
}
